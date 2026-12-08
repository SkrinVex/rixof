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
#include <cstring>
#include <cctype>
#include <charconv>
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
    bool is_transparent = false;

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
            if (plastic_user_defined && plastic_coef >= BEAM_PLASTIC_COEF_DEFAULT)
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

static std::vector<std::string> SplitArgs(const std::string& line, const char* separators = ", \t")
{
    std::vector<std::string> out;
    std::string cur;
    for (char ch : line)
    {
        if (std::strchr(separators, ch) != nullptr)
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
    // Used when commas separate arguments and a single field may contain spaces (e.g. descriptions/mesh names)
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

// Authentic upstream RigDef::Parser::TokenizeCurrentLine() separator parity:
// treats commas AND spaces/tabs simultaneously as token separators (so real-world mods
// with omitted commas like `134, 2.020,  0.689   0.296, l 1.2` or `21,43,37 u` parse
// identically to official Rigs of Rods), while still preserving explicit empty `,,` slots.
static std::vector<std::string> SplitRoRTokens(const std::string& line)
{
    if (line.find(',') == std::string::npos)
        return SplitArgs(line);
    std::vector<std::string> out;
    size_t start = 0;
    while (start <= line.size())
    {
        size_t comma = line.find(',', start);
        std::string part = (comma == std::string::npos) ? line.substr(start) : line.substr(start, comma - start);
        StringUtil::trim(part);
        if (part.empty())
        {
            if (comma != std::string::npos)
                out.push_back("");
        }
        else
        {
            auto sub = SplitArgs(part, " \t");
            for (auto& tok : sub)
                out.push_back(std::move(tok));
        }
        if (comma == std::string::npos)
            break;
        start = comma + 1;
    }
    return out;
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

// RoR axle references are one-based. A nonpositive alternate denotes a single-axle case.
static int ParseAxleRef(const std::string& token)
{
    int id = 0;
    const char* end = token.data() + token.size();
    const auto result = std::from_chars(token.data(), end, id);
    if (result.ec != std::errc() || result.ptr != end) return -2;
    return id > 0 ? id - 1 : -1;
}

static void AddDiffModes(Differential& diff, const std::string& options, bool betweenAxles)
{
    for (char mode : options)
    {
        switch (mode)
        {
        case 'l': diff.AddDifferentialType(LOCKED_DIFF); break;
        case 'o': diff.AddDifferentialType(OPEN_DIFF); break;
        case 's': diff.AddDifferentialType(SPLIT_DIFF); break;
        case 'v': diff.AddDifferentialType(VISCOUS_DIFF); break;
        }
    }
    if (diff.GetNumDiffTypes() == 0)
    {
        if (!betweenAxles) diff.AddDifferentialType(OPEN_DIFF);
        diff.AddDifferentialType(LOCKED_DIFF);
    }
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
    // Match upstream Collisions::defaultgm ("concrete")
    ar_submesh_ground_model.va = 3.0f;
    ar_submesh_ground_model.ms = 1.2f;
    ar_submesh_ground_model.mc = 0.75f;
    ar_submesh_ground_model.t2 = 0.01f;
    ar_submesh_ground_model.vs = 6.0f;
    ar_submesh_ground_model.alpha = 2.0f;
    ar_submesh_ground_model.strength = 1.0f;
    std::strncpy(ar_submesh_ground_model.name, "concrete", 255);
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
    m_step_dt = PHYSICS_DT;
    ar_rigid_chassis = false;
    m_rigid_active = false;
    m_rigid_partition_built = false;
    m_rigid_dirty = true;
    m_node_is_rigid.clear();
    m_rigid_nodes.clear();
    m_free_nodes.clear();
    m_rigid_local_offsets.clear();
    m_rigid_active_beams.clear();
    m_net_non_tyre_nodes.clear();
    m_net_snapshots.clear();
    m_net_clock_synced = false;
    m_net_proxy_mode = false;
    m_net_rest_basis_ready = false;
    m_net_proxy_wheel_angle = 0.0f;
    m_beam_step_scale.clear();
    m_beam_step_cap.clear();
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
    ar_rotators = nullptr;
    ar_num_rotators = 0;
    ar_submesh_tris.clear();
    ar_cinecam_nodes.clear();
    ar_camera_rail.clear();
    ar_cab_material.clear();
    m_node_id_to_index.clear();
    m_node_name_to_index.clear();
    ar_nodes_id.clear();
    ar_nodes_name.clear();
    ar_nodes_spawn_offsets.clear();
    ar_nodes_override_loadweights.clear();
    ar_minimass.clear();
    ar_beams_invisible.clear();
    ar_beams_user_defined.clear();
    ar_beams_diameter.clear();
    ar_beams_visual_cable.clear();
    ar_has_visual_cables = false;
    ar_num_nodes = 0;
    ar_num_beams = 0;
    ar_num_shocks = 0;
    ar_num_wheels = 0;
    m_num_proped_wheels = 0;
    ar_num_cameras = 0;
    ar_num_cabs = 0;
    ar_num_collcabs = 0;
    std::fill_n(ar_intra_collcabrate, MAX_CABS, collcab_rate_t{});
    std::fill_n(ar_inter_collcabrate, MAX_CABS, collcab_rate_t{});
    ar_engine_damage = 0.0f;
    ar_radiator_damage = 0.0f;
    ar_fuel_tank_damage = 0.0f;
    ar_oil_level = 1.0f;
    ar_coolant_level = 1.0f;
    ar_fuel_level = 1.0f;
    ar_engine_temp_c = s_thermal_cfg.normal_temp_c;
    ar_residual_heat = 0.0f;
    ar_coolant_pressure = 0.0f;
    ar_coolant_leak_flow = 0.0f;
    ar_thermal_wear = 0.0f;
    ar_oil_seize_progress = 0.0f;
    ar_oil_pressure_low = false;
    ar_engine_seized = false;
    ar_seize_sound_pending = false;
    ar_fire_intensity = 0.0f;
    ar_fire_risk = 0.0f;
    ar_fuel_tank_heat = 0.0f;
    ar_fire_timer = 0.0f;
    ar_fire_burn_rem = 0.0f;
    ar_fire_zone = 0;
    ar_exploded = false;
    m_recent_impact_heat = 0.0f;
    m_prev_broken_for_fire = 0;
    m_prev_deformed_for_fire = 0;
    ar_explosion_events.clear();
    m_radiator_beams.clear();
    m_engine_beams.clear();
    m_fuel_tank_beams.clear();
    m_radiator_nodes.clear();
    m_engine_bay_nodes.clear();
    m_oil_sump_nodes.clear();
    m_fuel_tank_nodes.clear();
    ar_num_contacters = 0;
    ar_num_contactable_nodes = 0;
    ar_collision_range = DEFAULT_COLLISION_RANGE;
    ar_submesh_ground_model_name.clear();
    ar_wheeldetachers.clear();
    ar_has_active_shocks = false;
    m_has_command_beams = false;
    ar_engine.reset();
    tc_mode = false;
    tc_pulse_state = false;
    tc_timer = 0.0f;
    tc_pulse_time = 0.0005f;
    tc_ratio = 1.0f;
    tc_wheelslip_constant = 0.25f;
    m_tractioncontrol = false;
    alb_mode = false;
    alb_pulse_state = false;
    alb_timer = 0.0f;
    alb_pulse_time = 0.0005f;
    alb_minspeed = 0.0f;
    alb_ratio = 1.0f;
    m_antilockbrake = false;
    m_has_fusedrag = false;
    m_fusealge_front = nullptr;
    m_fusealge_back = nullptr;
    m_fusealge_width = 0.0f;
    ar_fusedrag = Vector3::ZERO;
    ar_underwater_nodes = 0;
    ar_in_water = false;
    ar_managed_materials.clear();
    ar_flexbody_defs.clear();
    ar_prop_defs.clear();
    ar_prop_anims.clear();
    ar_flares.clear();
    ar_flare_materials.clear();
    ar_couplers.clear();
    ar_exhausts.clear();
    ar_exhaust_pos_node = NODENUM_INVALID;
    ar_exhaust_dir_node = NODENUM_INVALID;
    ar_ties.clear();
    ar_ropes.clear();
    ar_hooks.clear();
    ar_ropables.clear();
    ar_has_rope_beams = false;
    ar_lockgroups.clear();
    ar_triggers.clear();
    ar_animators.clear();
    ar_soundsources.clear();
    ar_spark_events.clear();
    ar_spark_events.reserve(16);
    ar_videocameras.clear();
    ar_forward_commands = false;
    ar_import_commands = false;
    ar_lockgroup_default_nolock = false;
    ar_tyre_pressure = 50.0f;
    ar_cc_enabled = false;
    ar_cc_target_speed_ms = 0.0f;
    m_wheel_beam_base_k.clear();
    m_net_cmd_progress.clear();
    ar_command_pairs.clear();
    ar_slidenodes.clear();
    for (int i = 1; i <= MAX_COMMANDS; ++i)
    {
        ar_command_key[i].beams.clear();
        ar_command_key[i].rotators.clear();
        ar_command_key[i].description.clear();
        ar_command_key[i].playerInputValue = 0.0f;
        ar_command_key[i].triggerInputValue = 0.0f;
        ar_command_key[i].commandValue = 0.0f;
        ar_command_key[i].commandValueState = 0;
    }
    ar_headlights_on = false;
    ar_headlight_mode = 0;
    ar_fog_lights_on = false;
    ar_beacons_on = false;
    ar_beacon_timer = 0.0f;
    ar_blinker_mode = 0;
    ar_blinker_timer = 0.0f;
    ar_blinker_phase = false;
    ar_trailer_has_power = false;
    ar_trailer_reverse_light = false;
    ar_speedo_max_kph = 140.0f;
    ar_flexbodies.clear();
    ar_wheel_visuals.clear();
    ar_loaded_meshes.clear();
    ar_loaded_submeshes.clear();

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
        COMMANDS, COMMANDS2, ROTATORS, ROTATORS2, SLIDENODES, RAILGROUPS, WHEELS, WHEELS2, MESHWHEELS, MESHWHEELS2, FLEXBODYWHEELS, WHEELDETACHERS,
        AXLES, INTERAXLES, TRANSFERCASE, CAMERAS, CAMERA_RAIL, CINECAM, CONTACTERS, FIXES, ROPABLES, HOOKS, FUSEDRAG, FLARES, FLARES2, FLARE_BINDINGS,
        EXHAUSTS, TIES, ROPES, LOCKGROUPS, TRIGGERS, ANIMATORS, SOUNDSOURCES, SOUNDSOURCES2, VIDEOCAMERA,
        SUBMESH_TEXCOORDS, SUBMESH_CAB, IGNORED
    };

    Section section = Section::NONE;
    ParserBeamDefaults beamDef;
    ParserNodeDefaults nodeDef;
    float globalMinimass = DEFAULT_MINIMASS;
    int currentDetacherGroup = DEFAULT_DETACHER_GROUP;
    bool currentSubmeshBackmesh = false;
    std::unordered_map<NodeNum_t, std::pair<float, float>> currentSubmeshTexcoords;

    struct DeferredFusedrag
    {
        std::string front_node;
        std::string rear_node;
        bool autocalc = false;
        float width = 0.0f;
        float area_coef = 1.0f;
    };
    std::vector<DeferredFusedrag> deferredFusedrags;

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
        std::string tyre_mesh;
        std::string band_material;
        ParserBeamDefaults bd;
        ParserNodeDefaults nd;
    };
    std::vector<DeferredWheel> deferredWheels;
    std::vector<wheeldetacher_t> deferredWheelDetachers;
    struct DeferredRotator
    {
        std::string axis1, axis2;
        std::string nodes1[4];
        std::string nodes2[4];
        float rate = 1.0f;
        int keyLeft = 0;
        int keyRight = 0;
        float force = ROTATOR_FORCE_DEFAULT;
        float tolerance = ROTATOR_TOLERANCE_DEFAULT;
        std::string description;
        float engineCoupling = 1.0f;
        bool needsEngine = false;
    };
    std::vector<DeferredRotator> deferredRotators;
    std::vector<std::array<std::string, 4>> deferredAxles;
    std::vector<std::string> deferredAxleOpts;
    struct InterAxleDef { int primary, secondary; std::string options; };
    std::vector<InterAxleDef> interAxles;
    std::vector<TransferCase> transferCases;
    std::vector<NodeNum_t> hookNodes;
    std::unordered_map<int, std::vector<NodeNum_t>> railGroups;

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
        if (allOpts.find('h') != std::string::npos)
        {
            hookNodes.push_back(idx);
        }
        // Upstream RoR legacy exhaust flags in `nodes`/`nodes2`: 'x' = emitter tip, 'y' = direction reference node
        if (allOpts.find('x') != std::string::npos)
        {
            ar_exhaust_pos_node = idx;
        }
        if (allOpts.find('y') != std::string::npos)
        {
            ar_exhaust_dir_node = idx;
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
        ar_beams_diameter.push_back(std::max(0.006f, bd.diameter));
        ar_beams_visual_cable.push_back(false);
        ar_num_beams = static_cast<int>(ar_beams_storage.size());
        ar_beams = ar_beams_storage.data();
        return idx;
    };

    // Pending engine options / turbo / torquecurve read in any order
    struct DeferredFlexBody
    {
        std::string refStr, xStr, yStr;
        Vector3 offset = Vector3::ZERO;
        Vector3 rotDeg = Vector3::ZERO;
        std::string meshName;
        std::vector<std::string> forsetLines;
    };
    struct DeferredProp
    {
        std::string refStr, xStr, yStr;
        Vector3 offset = Vector3::ZERO;
        Vector3 rotDeg = Vector3::ZERO;
        std::string meshName;
        bool isSteeringWheel = false;
        std::string steerMeshName;
        Vector3 steerOffset = Vector3::ZERO;
        float steerMaxAngle = 450.0f;
        std::vector<PropAnimDef> anims;
    };
    std::vector<DeferredFlexBody> deferredFlexBodies;
    std::vector<DeferredProp> deferredProps;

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
            auto args = SplitRoRTokens(line.substr(firstTok.size()));
            beamDef.user_defined = true;
            if (args.size() >= 1) { float v = ParseFloat(args[0], -1.f); beamDef.spring = (v < 0.f) ? DEFAULT_SPRING : v; }
            if (args.size() >= 2) { float v = ParseFloat(args[1], -1.f); beamDef.damp = (v < 0.f) ? DEFAULT_DAMP : v; }
            if (args.size() >= 3) { float v = ParseFloat(args[2], -1.f); beamDef.deform = (v < 0.f) ? BEAM_DEFORM : v; }
            if (args.size() >= 4) { float v = ParseFloat(args[3], -1.f); beamDef.breaking = (v < 0.f) ? BEAM_BREAK : v; }
            if (args.size() >= 5) { float v = ParseFloat(args[4], -1.f); beamDef.diameter = (v < 0.f) ? DEFAULT_BEAM_DIAMETER : v; }
            if (args.size() >= 6)
            {
                std::string matLow = args[5];
                StringUtil::toLowerCase(matLow);
                beamDef.is_transparent = (matLow.find("trans") != std::string::npos);
            }
            if (args.size() >= 7)
            {
                float v = ParseFloat(args[6], -1.f);
                if (v >= 0.f) { beamDef.plastic_coef = v; beamDef.plastic_user_defined = true; }
                else { beamDef.plastic_coef = BEAM_PLASTIC_COEF_DEFAULT; }
            }
            continue;
        }
        if (firstTok == "set_beam_defaults_scale")
        {
            auto args = SplitRoRTokens(line.substr(firstTok.size()));
            if (args.size() >= 1) beamDef.scale_spring = ParseFloat(args[0], 1.f);
            if (args.size() >= 2) beamDef.scale_damp = ParseFloat(args[1], 1.f);
            if (args.size() >= 3) beamDef.scale_deform = ParseFloat(args[2], 1.f);
            if (args.size() >= 4) beamDef.scale_break = ParseFloat(args[3], 1.f);
            continue;
        }
        if (firstTok == "set_node_defaults")
        {
            auto args = SplitRoRTokens(line.substr(firstTok.size()));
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
        if (firstTok == "rotators") { section = Section::ROTATORS; continue; }
        if (firstTok == "rotators2") { section = Section::ROTATORS2; continue; }
        if (firstTok == "slidenodes") { section = Section::SLIDENODES; continue; }
        if (firstTok == "railgroups") { section = Section::RAILGROUPS; continue; }
        if (firstTok == "wheels") { section = Section::WHEELS; continue; }
        if (firstTok == "wheels2") { section = Section::WHEELS2; continue; }
        if (firstTok == "meshwheels") { section = Section::MESHWHEELS; continue; }
        if (firstTok == "meshwheels2") { section = Section::MESHWHEELS2; continue; }
        if (firstTok == "flexbodywheels") { section = Section::FLEXBODYWHEELS; continue; }
        if (firstTok == "wheeldetachers") { section = Section::WHEELDETACHERS; continue; }
        if (firstTok == "transfercase" || firstTok == "interaxles")
        {
            section = firstTok == "transfercase" ? Section::TRANSFERCASE : Section::INTERAXLES;
            line.erase(0, firstTok.size());
            StringUtil::trim(line);
            if (line.empty()) continue;
        }
        if (firstTok == "axles") { section = Section::AXLES; continue; }
        if (firstTok == "cameras") { section = Section::CAMERAS; continue; }
        if (firstTok == "camerarail" || firstTok == "camerarails") { section = Section::CAMERA_RAIL; continue; }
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

        if (firstTok == "forset" && section == Section::FLEXBODIES && !deferredFlexBodies.empty())
        {
            deferredFlexBodies.back().forsetLines.push_back(line.substr(firstTok.size()));
            continue;
        }

        if (firstTok == "add_animation")
        {
            if (section == Section::PROPS && !deferredProps.empty())
            {
                std::string rest = line.substr(firstTok.size());
                auto args = SplitCommaOrSpaceKeepEmpty(rest);
                PropAnimDef anim;
                if (args.size() >= 1) anim.factor = ParseFloat(args[0], 0.0f);
                if (args.size() >= 2) anim.lowerLimit = ParseFloat(args[1], 0.0f);
                if (args.size() >= 3) anim.upperLimit = ParseFloat(args[2], 0.0f);
                for (size_t ai = 3; ai < args.size(); ++ai)
                {
                    std::string low = args[ai];
                    StringUtil::toLowerCase(low);
                    auto sp = low.find("source:");
                    if (sp != std::string::npos)
                    {
                        std::string v = low.substr(sp + 7);
                        StringUtil::trim(v);
                        anim.source = v;
                    }
                    auto mp = low.find("mode:");
                    if (mp != std::string::npos)
                    {
                        std::string v = low.substr(mp + 5);
                        StringUtil::trim(v);
                        anim.mode = v;
                    }
                }
                if (!anim.source.empty() && !anim.mode.empty())
                    deferredProps.back().anims.push_back(anim);
            }
            // IMPORTANT: Do NOT change `section`! Subsequent prop lines remain in Section::PROPS!
            continue;
        }

        if (firstTok == "anti_lock_brakes" || firstTok == "antilockbrakes")
        {
            auto args = SplitCommaOrSpaceKeepEmpty(line.substr(firstTok.size()));
            if (args.size() >= 2)
            {
                alb_ratio = Math::Clamp(ParseFloat(args[0], 1.0f), 1.0f, 20.0f);
                alb_minspeed = std::max(0.5f, ParseFloat(args[1], 0.0f) / 3.6f);
                float pulse = (args.size() >= 3) ? ParseFloat(args[2], 2000.0f) : 2000.0f;
                if (pulse <= 1.0f || pulse >= 2000.0f) pulse = 2000.0f;
                alb_pulse_time = 1.0f / pulse;
                alb_mode = true;
                for (size_t ai = 3; ai < args.size(); ++ai)
                {
                    std::string low = args[ai];
                    StringUtil::toLowerCase(low);
                    if (low.find("off") != std::string::npos) alb_mode = false;
                    else if (low.find("on") != std::string::npos) alb_mode = true;
                }
            }
            continue;
        }
        if (firstTok == "traction_control" || firstTok == "tractioncontrol")
        {
            auto args = SplitCommaOrSpaceKeepEmpty(line.substr(firstTok.size()));
            if (args.size() >= 2)
            {
                tc_ratio = Math::Clamp(ParseFloat(args[0], 1.0f), 1.0f, 20.0f);
                float pulse = (args.size() >= 4) ? ParseFloat(args[3], 2000.0f) : 2000.0f;
                if (pulse <= 1.0f || pulse >= 2000.0f) pulse = 2000.0f;
                tc_pulse_time = 1.0f / pulse;
                tc_mode = true;
                for (size_t ai = 4; ai < args.size(); ++ai)
                {
                    std::string low = args[ai];
                    StringUtil::toLowerCase(low);
                    if (low.find("off") != std::string::npos) tc_mode = false;
                    else if (low.find("on") != std::string::npos) tc_mode = true;
                }
            }
            continue;
        }
        if (firstTok == "fusedrag") { section = Section::FUSEDRAG; continue; }
        if (firstTok == "flares") { section = Section::FLARES; continue; }
        if (firstTok == "materialflarebindings") { section = Section::FLARE_BINDINGS; continue; }
        if (firstTok == "flares2" || firstTok == "flares3") { section = Section::FLARES2; continue; }
        if (firstTok == "hooks") { section = Section::HOOKS; continue; }
        if (firstTok == "forwardcommands") { ar_forward_commands = true; continue; }
        if (firstTok == "importcommands") { ar_import_commands = true; continue; }
        if (firstTok == "lockgroup_default_nolock") { ar_lockgroup_default_nolock = true; continue; }
        if (firstTok == "exhausts") { section = Section::EXHAUSTS; continue; }
        if (firstTok == "ties") { section = Section::TIES; continue; }
        if (firstTok == "ropes") { section = Section::ROPES; continue; }
        if (firstTok == "lockgroups") { section = Section::LOCKGROUPS; continue; }
        if (firstTok == "triggers") { section = Section::TRIGGERS; continue; }
        if (firstTok == "animators") { section = Section::ANIMATORS; continue; }
        if (firstTok == "soundsources") { section = Section::SOUNDSOURCES; continue; }
        if (firstTok == "soundsources2") { section = Section::SOUNDSOURCES2; continue; }
        if (firstTok == "videocamera") { section = Section::VIDEOCAMERA; continue; }

        if (firstTok == "submesh_groundmodel")
        {
            std::string gmName = line.substr(firstTok.size());
            StringUtil::trim(gmName);
            if (!gmName.empty()) ar_submesh_ground_model_name = gmName;
            continue;
        }
        if (firstTok == "set_collision_range")
        {
            auto args = SplitCommaOrSpaceKeepEmpty(line.substr(firstTok.size()));
            if (!args.empty())
            {
                float r = ParseFloat(args[0], DEFAULT_COLLISION_RANGE);
                if (r > 0.0f) ar_collision_range = r;
            }
            continue;
        }

        if (firstTok == "speedomax")
        {
            auto spToks = SplitRoRTokens(line);
            if (spToks.size() >= 2)
            {
                float smax = ParseFloat(spToks[1], 140.0f);
                if (smax >= 10.0f && smax <= 32000.0f)
                    ar_speedo_max_kph = smax;
            }
            continue;
        }

        if (firstTok == "particles" || firstTok == "custom_particles" ||
            firstTok == "meshwheels_config" ||
            firstTok == "author" || firstTok == "fileinfo" || firstTok == "guid" || firstTok == "fileformatversion" ||
            firstTok == "description" || firstTok == "help" || firstTok == "extcamera" || firstTok == "rollon" ||
            firstTok == "disabledefaultsounds" || firstTok == "envmap" || firstTok == "position_nodes" ||
            firstTok == "sectionconfig" || firstTok == "section" ||
            firstTok == "end_section" || firstTok == "collisionboxes" ||
            firstTok == "wings" || firstTok == "airbrakes" ||
            firstTok == "turboprops" || firstTok == "turbojets" || firstTok == "pistonprops" ||
            firstTok == "screwprops" || firstTok == "cruisecontrol" ||
            firstTok == "slopebrake" || firstTok == "speedlimiter" || firstTok == "guisettings" ||
            firstTok == "set_inertia_defaults" ||
            firstTok == "set_shadows" || firstTok == "rescuer" ||
            firstTok == "enable_advanced_deformation" || firstTok == "set_skeleton_settings" ||
            firstTok == "set_managedmaterials_options" || firstTok == "set_default_minimass" ||
            firstTok == "disable_camera_reset")
        {
            if (firstTok != "author" && firstTok != "fileinfo" && firstTok != "guid" &&
                firstTok != "fileformatversion" &&
                firstTok != "rollon" && firstTok != "disabledefaultsounds" && firstTok != "extcamera" &&
                firstTok != "end_section" && firstTok != "set_inertia_defaults" &&
                firstTok != "set_shadows" &&
                firstTok != "rescuer" && firstTok != "enable_advanced_deformation" &&
                firstTok != "set_managedmaterials_options" && firstTok != "set_default_minimass" &&
                firstTok != "disable_camera_reset" &&
                firstTok != "cruisecontrol")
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
            if (args.size() >= 3) ar_cab_material = args[2];
            section = Section::NONE;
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
            section = Section::NONE;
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
            if (args.size() < 10)
            {
                // Upstream RoR permits mixed comma + whitespace delimiters (e.g. "0.5 0.5, 0")
                std::string flat = line;
                for (char& ch : flat)
                {
                    if (ch == ',') ch = ' ';
                }
                auto fallback = SplitArgs(flat);
                if (fallback.size() >= 10)
                    args = std::move(fallback);
            }
            if (args.size() >= 10)
            {
                DeferredFlexBody dfb;
                dfb.refStr = args[0];
                dfb.xStr = args[1];
                dfb.yStr = args[2];
                dfb.offset = Vector3(ParseFloat(args[3]), ParseFloat(args[4]), ParseFloat(args[5]));
                dfb.rotDeg = Vector3(ParseFloat(args[6]), ParseFloat(args[7]), ParseFloat(args[8]));
                auto mtoks = SplitArgs(args[9]);
                if (!mtoks.empty()) dfb.meshName = mtoks[0];
                if (!dfb.meshName.empty())
                    deferredFlexBodies.push_back(std::move(dfb));
            }
            break;
        }
        case Section::PROPS:
        {
            auto args = SplitCommaOrSpaceKeepEmpty(line);
            if (args.size() < 10)
            {
                std::string flat = line;
                for (char& ch : flat)
                {
                    if (ch == ',') ch = ' ';
                }
                auto fallback = SplitArgs(flat);
                if (fallback.size() >= 10)
                    args = std::move(fallback);
            }
            if (args.size() >= 10)
            {
                DeferredProp dp;
                dp.refStr = args[0];
                dp.xStr = args[1];
                dp.yStr = args[2];
                dp.offset = Vector3(ParseFloat(args[3]), ParseFloat(args[4]), ParseFloat(args[5]));
                dp.rotDeg = Vector3(ParseFloat(args[6]), ParseFloat(args[7]), ParseFloat(args[8]));
                auto mtoks = SplitArgs(args[9]);
                if (!mtoks.empty()) dp.meshName = mtoks[0];
                if (mtoks.size() >= 2 && mtoks[1].find(".mesh") != std::string::npos)
                {
                    dp.isSteeringWheel = true;
                    dp.steerMeshName = mtoks[1];
                    float sx = (mtoks.size() >= 3) ? ParseFloat(mtoks[2], 0.f) : 0.f;
                    float sy = (args.size() >= 11) ? ParseFloat(args[10], 0.f) : 0.f;
                    float sz = (args.size() >= 12) ? ParseFloat(args[11], 0.f) : 0.f;
                    dp.steerOffset = Vector3(sx, sy, sz);
                    dp.steerMaxAngle = (args.size() >= 13) ? ParseFloat(args[12], 450.f) : 450.f;
                }
                if (!dp.meshName.empty())
                    deferredProps.push_back(std::move(dp));
            }
            break;
        }
        case Section::ENGINE:
        {
            auto args = SplitRoRTokens(line);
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
                section = Section::NONE;
            }
            break;
        }
        case Section::ENGOPTION:
        {
            auto args = SplitRoRTokens(line);
            hasEngOption = true;
            if (args.size() >= 1) eoInertia = ParseFloat(args[0], 10.f);
            if (args.size() >= 2 && !args[1].empty()) eoType = args[1][0];
            if (args.size() >= 3) eoClutch = ParseFloat(args[2], -1.f);
            if (args.size() >= 4) eoCtime = ParseFloat(args[3], 0.2f);
            if (args.size() >= 5) eoStime = ParseFloat(args[4], 0.5f);
            if (args.size() >= 6) eoPstime = ParseFloat(args[5], 0.2f);
            if (args.size() >= 7) eoIrpm = ParseFloat(args[6], 800.f);
            if (args.size() >= 8) eoSrpm = ParseFloat(args[7], 300.f);
            if (eoIrpm > 0.f && eoSrpm > 0.f && eoIrpm < eoSrpm)
                std::swap(eoIrpm, eoSrpm);
            if (args.size() >= 9) eoMaxMix = ParseFloat(args[8], 0.1f);
            if (args.size() >= 10) eoMinMix = ParseFloat(args[9], 0.0f);
            if (args.size() >= 11) eoBrake = ParseFloat(args[10], -1.f);
            section = Section::NONE;
            break;
        }
        case Section::TORQUECURVE:
        {
            auto args = SplitRoRTokens(line);
            if (args.size() == 1) namedTorqueModel = args[0];
            else if (args.size() >= 2) customTorqueCurvePts.emplace_back(ParseFloat(args[0]), ParseFloat(args[1]));
            break;
        }
        case Section::BRAKES:
        {
            // Authentic upstream RoR (ActorSpawner::ProcessBrakes, line 5549):
            // single-line section; parking_brake_force == -1 (or omitted) defaults to 2 * default_braking_force.
            auto args = SplitRoRTokens(line);
            if (!args.empty())
            {
                ar_brake_force = std::max(0.0f, ParseFloat(args[0], 30000.f));
                m_handbrake_force = 2.0f * ar_brake_force;
                if (args.size() >= 2 && !args[1].empty())
                {
                    float hbf = ParseFloat(args[1], -1.0f);
                    if (hbf >= 0.0f)
                        m_handbrake_force = hbf;
                }
                section = Section::NONE;
            }
            break;
        }
        case Section::NODES:
        case Section::NODES2:
        {
            auto args = SplitRoRTokens(line);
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
                    else
                    {
                        // Handle compact RoR syntax without space (e.g. "l150" in Ekeri drawbar trailer)
                        size_t lp = opts.find('l');
                        if (lp != std::string::npos && lp + 1 < opts.size() &&
                            (std::isdigit(static_cast<unsigned char>(opts[lp + 1])) || opts[lp + 1] == '.'))
                        {
                            lw = ParseFloat(opts.substr(lp + 1), -1.0f);
                            opts = opts.substr(0, lp + 1);
                        }
                    }
                }
                addNode(nid, nname, pos, opts, lw);
            }
            break;
        }
        case Section::HOOKS:
        {
            auto args = SplitCommaOrSpaceKeepEmpty(line);
            if (!args.empty())
            {
                NodeNum_t hn = resolveNode(args[0]);
                if (hn != NODENUM_INVALID)
                {
                    if (std::find(hookNodes.begin(), hookNodes.end(), hn) == hookNodes.end())
                        hookNodes.push_back(hn);

                    HookDef hd;
                    hd.node = hn;
                    hd.fromHooksSection = true;
                    for (size_t ai = 1; ai < args.size(); ++ai)
                    {
                        std::string tok = args[ai];
                        StringUtil::trim(tok);
                        if (tok.empty()) continue;
                        std::string low = tok;
                        StringUtil::toLowerCase(low);
                        auto parseKV = [&](const char* key, float& outVal) -> bool {
                            size_t kl = std::strlen(key);
                            if (low.rfind(key, 0) == 0 && low.size() > kl && (low[kl] == ':' || low[kl] == '='))
                            {
                                std::string val = tok.substr(kl + 1);
                                StringUtil::trim(val);
                                if (!val.empty()) outVal = ParseFloat(val, outVal);
                                return true;
                            }
                            return false;
                        };
                        auto parseKVI = [&](const char* key, int& outVal) -> bool {
                            size_t kl = std::strlen(key);
                            if (low.rfind(key, 0) == 0 && low.size() > kl && (low[kl] == ':' || low[kl] == '='))
                            {
                                std::string val = tok.substr(kl + 1);
                                StringUtil::trim(val);
                                if (!val.empty()) outVal = ParseInt(val, outVal);
                                return true;
                            }
                            return false;
                        };
                        if (parseKV("hookrange", hd.lockRange)) continue;
                        if (parseKV("speedcoef", hd.speedCoef)) continue;
                        if (parseKV("maxforce", hd.maxForce)) continue;
                        if (parseKV("shortlimit", hd.minLength)) continue;
                        if (parseKV("timer", hd.timerPreset)) continue;
                        if (parseKVI("group", hd.hookGroup)) continue;
                        if (parseKVI("hgroup", hd.hookGroup)) continue;
                        if (parseKVI("lockgroup", hd.lockGroup)) continue;
                        if (low == "self-lock" || low == "selflock") { hd.selfLock = true; continue; }
                        if (low == "auto-lock" || low == "autolock") { hd.autoLock = true; continue; }
                        if (low == "nodisable") { hd.noDisable = true; continue; }
                        if (low == "norope") { hd.noRope = true; continue; }
                        if (low == "visible") { hd.visible = true; continue; }
                        if (low == "invisible") { hd.visible = false; continue; }
                    }
                    hd.lockRange = std::max(0.15f, hd.lockRange);
                    hd.speedCoef = std::max(0.05f, hd.speedCoef);
                    hd.minLength = std::max(0.0f, hd.minLength);
                    ar_hooks.push_back(hd);
                }
            }
            break;
        }
        case Section::ROPABLES:
        {
            auto args = SplitRoRTokens(line);
            if (!args.empty())
            {
                NodeNum_t rn = resolveNode(args[0]);
                if (rn != NODENUM_INVALID)
                {
                    RopableDef rd;
                    rd.node = rn;
                    if (args.size() >= 2 && !args[1].empty())
                        rd.group = ParseInt(args[1], -1);
                    if (args.size() >= 3 && !args[2].empty())
                    {
                        std::string ml = args[2];
                        StringUtil::toLowerCase(ml);
                        rd.multilock = (ml == "1" || ml == "true" || ml == "yes");
                    }
                    ar_ropables.push_back(rd);
                }
            }
            break;
        }
        case Section::BEAMS:
        {
            auto args = SplitRoRTokens(line);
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
                    if (opts.find('r') != std::string::npos)
                    {
                        b.bounded = ROPE;
                        ar_has_rope_beams = true;
                        if (!ar_beams_invisible[bi])
                        {
                            ar_beams_visual_cable[bi] = true;
                            ar_has_visual_cables = true;
                        }
                    }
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
            auto args = SplitRoRTokens(line);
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
                    else { ar_beams_visual_cable[bi] = true; ar_has_visual_cables = true; }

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
            auto args = SplitRoRTokens(line);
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
                    else if (opts.find('M') != std::string::npos && b.L > 1e-4f)
                    {
                        sb = (b.L - sb) / b.L;
                        lb = (lb - b.L) / b.L;
                        if (lb < 0.0f) lb = 0.0f;
                        if (sb > 1.0f) sb = 1.0f;
                    }
                    b.L *= precomp;
                    b.refL *= precomp;
                    b.shortbound = sb;
                    b.longbound = lb;
                    b.bounded = SHOCK2;
                    b.bm_type = BEAM_HYDRO;
                    b.k = springin;
                    b.d = dampin;
                    b.strength = beamDef.breaking * 4.0f;
                    if (opts.find('i') != std::string::npos) ar_beams_invisible[bi] = true;
                    else { ar_beams_visual_cable[bi] = true; ar_has_visual_cables = true; }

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
        case Section::SHOCKS3:
        {
            auto args = SplitRoRTokens(line);
            if (args.size() >= 15)
            {
                NodeNum_t n1 = resolveNode(args[0]);
                NodeNum_t n2 = resolveNode(args[1]);
                if (n1 != NODENUM_INVALID && n2 != NODENUM_INVALID)
                {
                    int bi = addBeam(n1, n2, beamDef, currentDetacherGroup);
                    beam_t& b = ar_beams_storage[bi];
                    float springin = ParseFloat(args[2]);
                    float dampin = ParseFloat(args[3]);
                    float dslowin = ParseFloat(args[4]);
                    float splitin = ParseFloat(args[5]);
                    float dfastin = ParseFloat(args[6]);
                    float springout = ParseFloat(args[7]);
                    float dampout = ParseFloat(args[8]);
                    float dslowout = ParseFloat(args[9]);
                    float splitout = ParseFloat(args[10]);
                    float dfastout = ParseFloat(args[11]);
                    float sb = ParseFloat(args[12]);
                    float lb = ParseFloat(args[13]);
                    float precomp = ParseFloat(args[14], 1.0f);
                    std::string opts = (args.size() >= 16) ? args[15] : "";
                    if (opts.find('m') != std::string::npos && b.L > 1e-4f) { sb /= b.L; lb /= b.L; }
                    else if (opts.find('M') != std::string::npos && b.L > 1e-4f)
                    {
                        sb = (b.L - sb) / b.L;
                        lb = (lb - b.L) / b.L;
                        if (lb < 0.0f) lb = 0.0f;
                        if (sb > 1.0f) sb = 1.0f;
                    }
                    b.L *= precomp;
                    b.refL *= precomp;
                    b.shortbound = sb;
                    b.longbound = lb;
                    b.bounded = SHOCK3;
                    b.bm_type = BEAM_HYDRO;
                    b.k = springin;
                    b.d = dampin;
                    b.strength = beamDef.breaking * 4.0f;
                    if (opts.find('i') != std::string::npos) ar_beams_invisible[bi] = true;
                    else { ar_beams_visual_cable[bi] = true; ar_has_visual_cables = true; }

                    shock_t sh;
                    sh.beamid = bi;
                    sh.flags = SHOCK_FLAG_NORMAL | SHOCK_FLAG_ISSHOCK3;
                    sh.springin = springin; sh.dampin = dampin;
                    sh.dslowin = dslowin; sh.splitin = splitin; sh.dfastin = dfastin;
                    sh.springout = springout; sh.dampout = dampout;
                    sh.dslowout = dslowout; sh.splitout = splitout; sh.dfastout = dfastout;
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
            auto args = SplitRoRTokens(line);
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
            const bool isCmd2 = (section == Section::COMMANDS2);
            auto rawArgs = SplitCommaOrSpaceKeepEmpty(line);
            const size_t minArgs = isCmd2 ? 8 : 7;
            // Handle real-world RoR mod typos with a missing comma between numeric fields
            // (e.g. Terex-RT-130.truck line 1716: "181,185, 0.12, 0.12   1.0, 9000000000, 5, 6, i").
            std::vector<std::string> args;
            args.reserve(rawArgs.size() + 2);
            for (size_t ri = 0; ri < rawArgs.size(); ++ri)
            {
                if (args.size() < minArgs && !rawArgs[ri].empty() &&
                    rawArgs[ri].find_first_of(" \t") != std::string::npos)
                {
                    auto sub = SplitArgs(rawArgs[ri]);
                    for (auto& st : sub)
                        args.push_back(std::move(st));
                }
                else
                {
                    args.push_back(rawArgs[ri]);
                }
            }
            if (args.size() >= 2)
            {
                NodeNum_t n1 = resolveNode(args[0]);
                NodeNum_t n2 = resolveNode(args[1]);
                if (n1 != NODENUM_INVALID && n2 != NODENUM_INVALID && n1 != n2)
                {
                    int bi = addBeam(n1, n2, beamDef, currentDetacherGroup);
                    ar_beams_storage[bi].bm_type = BEAM_HYDRO;
                    ar_beams_invisible[bi] = true;

                    if (args.size() >= minArgs)
                    {
                        float rateShort = ParseFloat(args[2], 1.0f);
                        float rateLong = isCmd2 ? ParseFloat(args[3], rateShort) : rateShort;
                        size_t off = isCmd2 ? 4 : 3;
                        float shortLim = ParseFloat(args[off + 0], 1.0f);
                        float longLim = ParseFloat(args[off + 1], 1.0f);
                        int keyShort = ParseInt(args[off + 2], 0);
                        int keyLong = ParseInt(args[off + 3], 0);

                        std::string opts;
                        std::string desc;
                        if (args.size() > off + 4 && !args[off + 4].empty())
                        {
                            // RoR allows either "ifp Front_Left_Door" in one comma field or separated by comma.
                            // NEVER swallow args[off + 5] (description) into opts when args[off + 4] is empty!
                            auto otoks = SplitArgs(args[off + 4]);
                            if (!otoks.empty()) opts = otoks[0];
                            for (size_t di = 1; di < otoks.size(); ++di)
                            {
                                if (!desc.empty()) desc += " ";
                                desc += otoks[di];
                            }
                        }
                        if (args.size() > off + 5 && !args[off + 5].empty())
                        {
                            const std::string& dfield = args[off + 5];
                            char c0 = dfield[0];
                            if (!((c0 >= '0' && c0 <= '9') || c0 == '-' || c0 == '.'))
                            {
                                if (!desc.empty()) desc += " ";
                                desc += dfield;
                            }
                        }
                        if (opts.find('i') == std::string::npos)
                            ar_beams_invisible[bi] = false;

                        if (opts.find('r') != std::string::npos)
                        {
                            ar_beams_storage[bi].bounded = ROPE;
                            ar_has_rope_beams = true;
                        }
                        if (!ar_beams_invisible[bi] && (!beamDef.is_transparent || ar_beams_storage[bi].bounded == ROPE))
                        {
                            ar_beams_visual_cable[bi] = true;
                            ar_has_visual_cables = true;
                        }

                        const bool validShort = (keyShort >= 1 && keyShort <= MAX_COMMANDS);
                        const bool validLong = (keyLong >= 1 && keyLong <= MAX_COMMANDS);
                        if (validShort || validLong)
                        {
                            auto state = std::make_shared<commandbeam_state_t>();
                            const bool is1p = (opts.find('p') != std::string::npos);
                            const bool is1pc = (opts.find('o') != std::string::npos);
                            const bool isAuto = (opts.find('c') != std::string::npos);
                            const bool isForceRest = (opts.find('f') != std::string::npos);
                            // In upstream RoR, 'n' in command options means "normal / no special flags" (NOT needsEngine!).
                            // Real needsEngine in commands2 is the separate boolean field at args[off + 11].
                            float engCoupling = 1.0f;
                            bool needsEng = false;
                            if (isCmd2)
                            {
                                if (args.size() > off + 10 && !args[off + 10].empty())
                                    engCoupling = ParseFloat(args[off + 10], 1.0f);
                                if (args.size() > off + 11 && !args[off + 11].empty())
                                {
                                    std::string nb = args[off + 11];
                                    StringUtil::toLowerCase(nb);
                                    needsEng = (nb == "true" || nb == "1" || nb == "yes");
                                }
                            }

                            commandbeam_t cbShort;
                            cbShort.cmb_beam_index = static_cast<uint16_t>(bi);
                            cbShort.cmb_speed = std::fabs(rateShort);
                            cbShort.cmb_boundary_length = shortLim;
                            cbShort.cmb_center_length = 1.0f;
                            cbShort.cmb_engine_coupling = needsEng ? engCoupling : 0.0f;
                            cbShort.cmb_is_contraction = true;
                            cbShort.cmb_is_force_restricted = isForceRest;
                            cbShort.cmb_needs_engine = needsEng;
                            cbShort.cmb_is_autocentering = isAuto;
                            cbShort.cmb_plays_sound = false;
                            cbShort.cmb_is_1press = is1p;
                            cbShort.cmb_is_1press_center = is1pc;
                            cbShort.cmb_state = state;

                            commandbeam_t cbLong = cbShort;
                            cbLong.cmb_speed = std::fabs(rateLong);
                            cbLong.cmb_boundary_length = longLim;
                            cbLong.cmb_is_contraction = false;

                            if (validShort)
                                ar_command_key[keyShort].beams.push_back(cbShort);
                            if (validLong)
                                ar_command_key[keyLong].beams.push_back(cbLong);
                            if (!desc.empty())
                            {
                                if (validShort && ar_command_key[keyShort].description.empty()) ar_command_key[keyShort].description = desc;
                                if (validLong && ar_command_key[keyLong].description.empty()) ar_command_key[keyLong].description = desc;
                            }
                            m_has_command_beams = true;

                            // Group beams sharing the same key pair (in either direction: (k1,k2) or (k2,k1)!)
                            if (validShort && validLong)
                            {
                                CommandPairInfo* existing = nullptr;
                                bool swapped = false;
                                for (auto& cp : ar_command_pairs)
                                {
                                    if (cp.shortKey == keyShort && cp.longKey == keyLong)
                                    {
                                        existing = &cp;
                                        swapped = false;
                                        break;
                                    }
                                    if (cp.shortKey == keyLong && cp.longKey == keyShort)
                                    {
                                        existing = &cp;
                                        swapped = true;
                                        break;
                                    }
                                }
                                if (existing)
                                {
                                    existing->beamIndices.push_back(bi);
                                    existing->beamRefs.push_back({bi, shortLim, longLim, swapped});
                                    if (existing->description.empty() && !desc.empty())
                                        existing->description = desc;
                                    if (is1p || is1pc)
                                        existing->is1Press = true;
                                }
                                else
                                {
                                    CommandPairInfo cp;
                                    cp.shortKey = keyShort;
                                    cp.longKey = keyLong;
                                    cp.description = desc;
                                    cp.is1Press = (is1p || is1pc);
                                    cp.shortBound = shortLim;
                                    cp.longBound = longLim;
                                    cp.beamIndices.push_back(bi);
                                    cp.beamRefs.push_back({bi, shortLim, longLim, false});
                                    ar_command_pairs.push_back(std::move(cp));
                                }
                            }
                        }
                    }
                }
            }
            break;
        }
        case Section::ROTATORS:
        case Section::ROTATORS2:
        {
            auto args = SplitCommaOrSpaceKeepEmpty(line);
            const bool isRot2 = (section == Section::ROTATORS2);
            const size_t minArgs = isRot2 ? 16u : 13u;
            if (args.size() >= minArgs)
            {
                DeferredRotator dr;
                dr.axis1 = args[0];
                dr.axis2 = args[1];
                for (int k = 0; k < 4; ++k)
                {
                    dr.nodes1[k] = args[2 + k];
                    dr.nodes2[k] = args[6 + k];
                }
                dr.rate = ParseFloat(args[10], 1.0f);
                dr.keyLeft = ParseInt(args[11], 0);
                dr.keyRight = ParseInt(args[12], 0);
                size_t off = 0;
                if (isRot2)
                {
                    dr.force = ParseFloat(args[13], ROTATOR_FORCE_DEFAULT);
                    dr.tolerance = ParseFloat(args[14], ROTATOR_TOLERANCE_DEFAULT);
                    dr.description = args[15];
                    StringUtil::trim(dr.description);
                    off = 3;
                }
                if (args.size() > 17 + off && !args[17 + off].empty())
                    dr.engineCoupling = ParseFloat(args[17 + off], 1.0f);
                if (args.size() > 18 + off && !args[18 + off].empty())
                {
                    std::string nb = args[18 + off];
                    StringUtil::toLowerCase(nb);
                    dr.needsEngine = (nb == "true" || nb == "1" || nb == "yes");
                }
                deferredRotators.push_back(std::move(dr));
            }
            break;
        }
        case Section::RAILGROUPS:
        {
            auto args = SplitRoRTokens(line);
            if (args.size() >= 3)
            {
                int gid = ParseInt(args[0], -1);
                if (gid >= 0)
                {
                    auto& vec = railGroups[gid];
                    for (size_t ai = 1; ai < args.size(); ++ai)
                    {
                        const std::string& tok = args[ai];
                        auto dash = tok.find('-');
                        if (dash != std::string::npos && dash > 0 && dash + 1 < tok.size())
                        {
                            int a = ParseInt(tok.substr(0, dash), -1);
                            int b = ParseInt(tok.substr(dash + 1), -1);
                            if (a >= 0 && b >= a)
                            {
                                for (int id = a; id <= b; ++id)
                                {
                                    NodeNum_t rn = resolveNode(std::to_string(id));
                                    if (rn != NODENUM_INVALID) vec.push_back(rn);
                                }
                            }
                        }
                        else
                        {
                            NodeNum_t rn = resolveNode(tok);
                            if (rn != NODENUM_INVALID) vec.push_back(rn);
                        }
                    }
                }
            }
            break;
        }
        case Section::SLIDENODES:
        {
            auto args = SplitRoRTokens(line);
            if (args.size() >= 2)
            {
                NodeNum_t sn = resolveNode(args[0]);
                if (sn != NODENUM_INVALID)
                {
                    SlideNodeDef def;
                    def.slideNode = sn;
                    for (size_t ai = 1; ai < args.size(); ++ai)
                    {
                        if (args[ai].empty()) continue;
                        char c0 = static_cast<char>(std::tolower(static_cast<unsigned char>(args[ai][0])));
                        if (c0 == 's' && args[ai].size() > 1)
                            def.spring = std::max(1000.0f, ParseFloat(args[ai].substr(1), def.spring));
                        else if (c0 == 'b' && args[ai].size() > 1)
                            def.breakForce = std::max(0.0f, ParseFloat(args[ai].substr(1), 0.0f));
                        else if (c0 == 'g' && args[ai].size() > 1)
                        {
                            int gid = ParseInt(args[ai].substr(1), -1);
                            auto it = railGroups.find(gid);
                            if (it != railGroups.end())
                            {
                                for (NodeNum_t rn : it->second)
                                    def.railNodes.push_back(rn);
                            }
                        }
                        else if (c0 == 't' || c0 == 'r' || c0 == 'd' || c0 == 'c' || c0 == 'q')
                            continue;
                        else
                        {
                            NodeNum_t rn = resolveNode(args[ai]);
                            if (rn != NODENUM_INVALID)
                                def.railNodes.push_back(rn);
                        }
                    }
                    if (def.railNodes.size() >= 2)
                        ar_slidenodes.push_back(std::move(def));
                }
            }
            break;
        }
        case Section::WHEELS:
        {
            auto args = SplitArgs(line, ", \t:|");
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
        {
            auto args = SplitArgs(line, ", \t:|");
            if (args.size() >= 15)
            {
                // Upstream RigDef_Parser::ParseWheel2 order:
                // rim_radius, tyre_radius, width, num_rays, n1, n2, snode, braking, propulsion, arm, mass,
                // rim_spring, rim_damp, tyre_spring, tyre_damp, [face_mat, band_mat]
                DeferredWheel dw;
                dw.type = 1;
                dw.rim_radius = ParseFloat(args[0], 0.25f);
                dw.radius = ParseFloat(args[1], 0.45f);
                dw.width = ParseFloat(args[2], 0.3f);
                dw.num_rays = static_cast<unsigned int>(std::max(4, ParseInt(args[3], 12)));
                dw.n1 = args[4];
                dw.n2 = args[5];
                dw.snode = args[6];
                dw.braking = ParseInt(args[7], 1);
                dw.propulsion = ParseInt(args[8], 0);
                dw.arm = args[9];
                dw.mass = ParseFloat(args[10], 100.0f);
                dw.rim_spring = ParseFloat(args[11], 800000.0f);
                dw.rim_damp = ParseFloat(args[12], 4000.0f);
                dw.tyre_spring = ParseFloat(args[13], 400000.0f);
                dw.tyre_damp = ParseFloat(args[14], 3000.0f);
                if (args.size() >= 17) dw.band_material = args[16];
                dw.bd = beamDef;
                dw.nd = nodeDef;
                deferredWheels.push_back(dw);
            }
            break;
        }
        case Section::FLEXBODYWHEELS:
        {
            auto args = SplitArgs(line, ", \t:|");
            if (args.size() >= 15)
            {
                // Upstream RigDef_Parser::ParseFlexBodyWheel order:
                // tyre_radius, rim_radius, width, num_rays, n1, n2, snode, braking, propulsion, arm, mass,
                // tyre_spring, tyre_damp, rim_spring, rim_damp, side, [rim_mesh, tyre_mesh]
                DeferredWheel dw;
                dw.type = 4;
                dw.radius = ParseFloat(args[0], 0.45f);
                dw.rim_radius = ParseFloat(args[1], 0.25f);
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
                dw.rim_spring = ParseFloat(args[13], 800000.0f);
                dw.rim_damp = ParseFloat(args[14], 4000.0f);
                if (args.size() >= 16)
                {
                    std::string sideStr = args[15];
                    StringUtil::toLowerCase(sideStr);
                    dw.rim_reverse = (!sideStr.empty() && sideStr[0] != 'r');
                }
                if (args.size() >= 17) dw.rim_mesh = args[16];
                if (args.size() >= 18) dw.tyre_mesh = args[17];
                dw.bd = beamDef;
                dw.nd = nodeDef;
                deferredWheels.push_back(dw);
            }
            break;
        }
        case Section::WHEELDETACHERS:
        {
            auto args = SplitRoRTokens(line);
            if (args.size() >= 2)
            {
                wheeldetacher_t wd;
                wd.wd_wheel_id = ParseInt(args[0], -1);
                wd.wd_detacher_group = ParseInt(args[1], DEFAULT_DETACHER_GROUP);
                if (wd.wd_wheel_id >= 0)
                    deferredWheelDetachers.push_back(wd);
            }
            break;
        }
        case Section::MESHWHEELS:
        case Section::MESHWHEELS2:
        {
            auto args = SplitArgs(line, ", \t:|");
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
                dw.rim_spring = (section == Section::MESHWHEELS2) ? beamDef.spring : dw.tyre_spring;
                dw.rim_damp = (section == Section::MESHWHEELS2) ? beamDef.damp : dw.tyre_damp;
                if (args.size() >= 14)
                {
                    std::string sideStr = args[13];
                    StringUtil::toLowerCase(sideStr);
                    dw.rim_reverse = (!sideStr.empty() && sideStr[0] != 'r');
                }
                if (args.size() >= 15) dw.rim_mesh = args[14];
                if (args.size() >= 16) dw.band_material = args[15];
                dw.bd = beamDef;
                dw.nd = nodeDef;
                deferredWheels.push_back(dw);
            }
            break;
        }
        case Section::TRANSFERCASE:
        {
            auto args = SplitArgs(line);
            if (args.size() < 2) break;
            std::vector<float> ratios{1.f};
            for (size_t i = 4; i < args.size(); ++i)
            {
                float ratio = ParseFloat(args[i]);
                if (std::isfinite(ratio) && ratio > 1.f && std::find(ratios.begin(), ratios.end(), ratio) == ratios.end())
                    ratios.push_back(ratio);
            }
            transferCases.emplace_back(ParseAxleRef(args[0]), ParseAxleRef(args[1]),
                args.size() < 3 || ParseInt(args[2]) != 0, args.size() > 3 && ParseInt(args[3]) != 0, std::move(ratios));
            break;
        }
        case Section::INTERAXLES:
        {
            auto args = SplitCommaOrSpaceKeepEmpty(line);
            if (args.size() < 2) break;
            std::string options;
            if (args.size() > 2)
            {
                const auto& property = args[2];
                if (property.size() < 3 || property.compare(0, 2, "d(") != 0 || property.back() != ')') break;
                options = property.substr(2, property.size() - 3);
            }
            interAxles.push_back({ParseAxleRef(args[0]), ParseAxleRef(args[1]), options});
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
            auto args = SplitRoRTokens(line);
            if (args.size() >= 3 && ar_num_cameras < MAX_CAMERAS)
            {
                ar_camera_node_pos[ar_num_cameras] = resolveNode(args[0]);
                ar_camera_node_dir[ar_num_cameras] = resolveNode(args[1]);
                ar_camera_node_roll[ar_num_cameras] = resolveNode(args[2]);
                ar_num_cameras++;
            }
            break;
        }
        case Section::CAMERA_RAIL:
        {
            const auto ref = line.substr(0, line.find_first_of(" \t,"));
            if (!m_node_name_to_index.count(ref) && ref.find_first_not_of("-0123456789") != std::string::npos) break;
            const auto node = resolveNode(ref);
            if (node != NODENUM_INVALID && node < ar_nodes_storage.size()) ar_camera_rail.push_back(node);
            break;
        }
        case Section::CINECAM:
        {
            auto args = SplitRoRTokens(line);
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
                        // Upstream ActorSpawner::ProcessCinecam keeps unscaled breaking_threshold from AddBeam()
                        ar_beams_storage[bi].strength = beamDef.breaking;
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
        case Section::FUSEDRAG:
        {
            auto args = SplitRoRTokens(line);
            if (args.size() >= 3)
            {
                DeferredFusedrag df;
                df.front_node = args[0];
                df.rear_node = args[1];
                std::string modeStr = args[2];
                StringUtil::toLowerCase(modeStr);
                if (modeStr == "autocalc")
                {
                    df.autocalc = true;
                    df.area_coef = (args.size() >= 4) ? ParseFloat(args[3], 1.0f) : 1.0f;
                }
                else
                {
                    df.width = ParseFloat(args[2], 0.0f);
                }
                deferredFusedrags.push_back(df);
            }
            break;
        }
        case Section::FLARE_BINDINGS:
        {
            auto fields = SplitArgs(line);
            if (fields.size() >= 2) ar_flare_materials.emplace_back(ParseInt(fields[0], -1), fields[1]);
            break;
        }
        case Section::FLARES:
        case Section::FLARES2:
        {
            auto args = SplitCommaOrSpaceKeepEmpty(line);
            const bool isF2 = (section == Section::FLARES2);
            const size_t minArgs = isF2 ? 6 : 5;
            if (args.size() >= minArgs)
            {
                NodeNum_t r = resolveNode(args[0]);
                NodeNum_t x = resolveNode(args[1]);
                NodeNum_t y = resolveNode(args[2]);
                if (r != NODENUM_INVALID && x != NODENUM_INVALID && y != NODENUM_INVALID)
                {
                    FlareDef fd;
                    fd.refNode = r;
                    fd.xNode = x;
                    fd.yNode = y;
                    fd.offsetX = ParseFloat(args[3], 0.0f);
                    fd.offsetY = ParseFloat(args[4], 0.0f);
                    fd.offsetZ = isF2 ? ParseFloat(args[5], 0.0f) : 1.0f;
                    size_t ti = isF2 ? 6 : 5;
                    if (args.size() > ti && !args[ti].empty())
                        fd.type = args[ti][0];
                    if (args.size() > ti + 1 && !args[ti + 1].empty())
                        fd.controlNumber = ParseInt(args[ti + 1], -1);
                    size_t si = ti + 3;
                    if (args.size() > si)
                    {
                        auto stoks = SplitArgs(args[si]);
                        if (!stoks.empty()) fd.size = std::max(0.05f, ParseFloat(stoks[0], 0.3f));
                        if (stoks.size() >= 2) fd.material = stoks[1];
                    }
                    if (args.size() > si + 1 && fd.material.empty())
                        fd.material = args[si + 1];
                    ar_flares.push_back(fd);
                }
            }
            break;
        }
        case Section::SUBMESH_TEXCOORDS:
        {
            auto args = SplitRoRTokens(line);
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
            auto args = SplitRoRTokens(line);
            if (args.size() >= 3)
            {
                NodeNum_t n0 = resolveNode(args[0]);
                NodeNum_t n1 = resolveNode(args[1]);
                NodeNum_t n2 = resolveNode(args[2]);
                if (n0 != NODENUM_INVALID && n1 != NODENUM_INVALID && n2 != NODENUM_INVALID)
                {
                    SubmeshCabTri tri;
                    tri.nodes[0] = n0; tri.nodes[1] = n1; tri.nodes[2] = n2;
                    {
                        const Vector3& rp0 = ar_nodes_storage[n0].AbsPosition;
                        const Vector3& rp1 = ar_nodes_storage[n1].AbsPosition;
                        const Vector3& rp2 = ar_nodes_storage[n2].AbsPosition;
                        tri.rest_max_edge = std::max(
                            rp0.distance(rp1),
                            std::max(rp1.distance(rp2), rp2.distance(rp0)));
                    }
                    auto t0 = currentSubmeshTexcoords.find(n0);
                    auto t1 = currentSubmeshTexcoords.find(n1);
                    auto t2 = currentSubmeshTexcoords.find(n2);
                    if (t0 != currentSubmeshTexcoords.end()) { tri.u[0] = t0->second.first; tri.v[0] = t0->second.second; }
                    if (t1 != currentSubmeshTexcoords.end()) { tri.u[1] = t1->second.first; tri.v[1] = t1->second.second; }
                    if (t2 != currentSubmeshTexcoords.end()) { tri.u[2] = t2->second.first; tri.v[2] = t2->second.second; }
                    tri.has_texcoords = t0 != currentSubmeshTexcoords.end() && t1 != currentSubmeshTexcoords.end() &&
                                        t2 != currentSubmeshTexcoords.end();
                    tri.backmesh = currentSubmeshBackmesh;

                    std::string opts = (args.size() >= 4) ? args[3] : "";
                    // Upstream ActorSpawner::ProcessSubmesh (line 1428): only 'c', 'p', 'u' mark a cab contactable
                    tri.contact = (opts.find('c') != std::string::npos ||
                                   opts.find('p') != std::string::npos ||
                                   opts.find('u') != std::string::npos);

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
        case Section::EXHAUSTS:
        {
            auto args = SplitCommaOrSpaceKeepEmpty(line);
            if (args.size() < 2)
            {
                std::string flat = line;
                for (char& ch : flat)
                {
                    if (ch == ',') ch = ' ';
                }
                args = SplitArgs(flat);
            }
            if (args.size() >= 2)
            {
                NodeNum_t nEmit = resolveNode(args[0]);
                NodeNum_t nDir = resolveNode(args[1]);
                if (nEmit != NODENUM_INVALID && nDir != NODENUM_INVALID && nEmit != nDir)
                {
                    ExhaustDef ed;
                    ed.emitterNode = nEmit;
                    ed.directionNode = nDir;
                    if (args.size() >= 4)
                    {
                        ed.isOldFormat = true;
                        ed.materialName = args[3];
                    }
                    else if (args.size() >= 3)
                    {
                        ed.materialName = args[2];
                    }
                    ar_exhausts.push_back(std::move(ed));
                }
            }
            break;
        }
        case Section::TIES:
        {
            auto args = SplitRoRTokens(line);
            if (args.size() >= 5)
            {
                NodeNum_t root = resolveNode(args[0]);
                if (root != NODENUM_INVALID)
                {
                    TieDef td;
                    td.rootNode = root;
                    td.maxReachLength = std::max(0.5f, ParseFloat(args[1], 3.0f));
                    td.autoShrinkRate = ParseFloat(args[2], 0.0f);
                    td.minLength = std::max(0.0f, ParseFloat(args[3], 0.1f));
                    td.maxLength = std::max(0.0f, ParseFloat(args[4], 1.0f));
                    if (args.size() >= 6)
                    {
                        td.invisible = (args[5].find('i') != std::string::npos);
                    }
                    if (args.size() >= 7 && !args[6].empty())
                        td.maxStress = std::max(10000.0f, ParseFloat(args[6], 100000.0f));
                    if (args.size() >= 8 && !args[7].empty())
                        td.group = ParseInt(args[7], -1);
                    ar_ties.push_back(td);
                }
            }
            break;
        }
        case Section::ROPES:
        {
            auto args = SplitRoRTokens(line);
            if (args.size() >= 2)
            {
                NodeNum_t n1 = resolveNode(args[0]);
                NodeNum_t n2 = resolveNode(args[1]);
                if (n1 != NODENUM_INVALID && n2 != NODENUM_INVALID && n1 != n2)
                {
                    RopeDef rd;
                    rd.nodeA = n1;
                    rd.nodeB = n2;
                    if (args.size() >= 3)
                        rd.invisible = (args[2].find('i') != std::string::npos);
                    ar_ropes.push_back(rd);
                    ar_has_rope_beams = true;
                    int bi = addBeam(n1, n2, beamDef, currentDetacherGroup);
                    if (bi >= 0 && bi < ar_num_beams)
                    {
                        // Upstream ActorSpawner::ProcessRope: bounded = ROPE, bm_type = BEAM_HYDRO (no artificial k/d clamp)
                        ar_beams_storage[bi].bounded = ROPE;
                        ar_beams_storage[bi].bm_type = BEAM_HYDRO;
                        ar_beams_invisible[bi] = rd.invisible;
                        if (!rd.invisible)
                        {
                            ar_beams_visual_cable[bi] = true;
                            ar_has_visual_cables = true;
                        }
                    }
                }
            }
            break;
        }
        case Section::LOCKGROUPS:
        {
            auto args = SplitRoRTokens(line);
            if (args.size() >= 2)
            {
                int grp = ParseInt(args[0], -1);
                for (size_t ai = 1; ai < args.size(); ++ai)
                {
                    const std::string& tok = args[ai];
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
                                if (nid != NODENUM_INVALID)
                                {
                                    ar_lockgroups.push_back({grp, nid});
                                    ar_nodes_storage[nid].nd_lockgroup = grp;
                                }
                            }
                        }
                    }
                    else
                    {
                        NodeNum_t nid = resolveNode(tok);
                        if (nid != NODENUM_INVALID)
                        {
                            ar_lockgroups.push_back({grp, nid});
                            ar_nodes_storage[nid].nd_lockgroup = grp;
                        }
                    }
                }
            }
            break;
        }
        case Section::TRIGGERS:
        {
            auto args = SplitRoRTokens(line);
            if (args.size() >= 6)
            {
                NodeNum_t n1 = resolveNode(args[0]);
                NodeNum_t n2 = resolveNode(args[1]);
                if (n1 != NODENUM_INVALID && n2 != NODENUM_INVALID && n1 != n2)
                {
                    TriggerDef tr;
                    tr.nodeA = n1;
                    tr.nodeB = n2;
                    tr.contractionLimit = ParseFloat(args[2], 0.9f);
                    tr.expansionLimit = ParseFloat(args[3], 1.1f);
                    tr.shortBoundKey = ParseInt(args[4], 0);
                    tr.longBoundKey = ParseInt(args[5], 0);
                    if (args.size() >= 7)
                    {
                        const std::string& opts = args[6];
                        tr.engineTrigger = (opts.find('E') != std::string::npos);
                        tr.hookToggle = (opts.find('H') != std::string::npos || opts.find('h') != std::string::npos);
                        tr.blocker = (opts.find('B') != std::string::npos || opts.find('b') != std::string::npos);
                        tr.autoLock = (opts.find('A') != std::string::npos);
                    }
                    ar_triggers.push_back(tr);
                }
            }
            break;
        }
        case Section::ANIMATORS:
        {
            auto args = SplitCommaOrSpaceKeepEmpty(line);
            if (args.size() >= 4)
            {
                NodeNum_t n1 = resolveNode(args[0]);
                NodeNum_t n2 = resolveNode(args[1]);
                if (n1 != NODENUM_INVALID && n2 != NODENUM_INVALID && n1 != n2)
                {
                    AnimatorDef ad;
                    ad.nodeA = n1;
                    ad.nodeB = n2;
                    ad.rate = ParseFloat(args[2], 1.0f);
                    for (size_t ai = 3; ai < args.size(); ++ai)
                    {
                        std::string tok = args[ai];
                        StringUtil::trim(tok);
                        std::string low = tok;
                        StringUtil::toLowerCase(low);
                        auto parseKV = [&](const char* key, float& outVal) -> bool {
                            size_t kl = std::strlen(key);
                            if (low.rfind(key, 0) == 0 && low.size() > kl + 1 && (low[kl] == ':' || low[kl] == '='))
                            {
                                outVal = ParseFloat(tok.substr(kl + 1), outVal);
                                return true;
                            }
                            return false;
                        };
                        if (parseKV("shortlimit", ad.shortLimit)) continue;
                        if (parseKV("longlimit", ad.longLimit)) continue;
                        if (parseKV("upperlimit", ad.upperLimit)) continue;
                        if (parseKV("lowerlimit", ad.lowerLimit)) continue;
                        if (low == "throttle" || low == "brake" || low == "steering" ||
                            low == "speedo" || low == "rpm" || low == "clutch" ||
                            low == "gear" || low == "lights" || low == "airspeed" ||
                            low == "wheelspeed" || low == "turbopsi")
                        {
                            ad.source = low;
                        }
                    }
                    if (!ad.source.empty())
                    {
                        int bi = addBeam(n1, n2, beamDef, currentDetacherGroup);
                        if (bi >= 0 && bi < ar_num_beams)
                        {
                            ar_beams_storage[bi].bm_type = BEAM_HYDRO;
                            ad.beamIndex = bi;
                            ad.refLength = ar_beams_storage[bi].refL;
                            ar_animators.push_back(std::move(ad));
                        }
                    }
                }
            }
            break;
        }
        case Section::SOUNDSOURCES:
        {
            auto args = SplitCommaOrSpaceKeepEmpty(line);
            if (args.size() >= 2)
            {
                NodeNum_t nid = resolveNode(args[0]);
                if (nid != NODENUM_INVALID && !args[1].empty())
                    ar_soundsources.push_back({nid, args[1], -2});
            }
            break;
        }
        case Section::SOUNDSOURCES2:
        {
            auto args = SplitCommaOrSpaceKeepEmpty(line);
            if (args.size() >= 3)
            {
                NodeNum_t nid = resolveNode(args[0]);
                if (nid != NODENUM_INVALID && !args[2].empty())
                    ar_soundsources.push_back({nid, args[2], ParseInt(args[1], -2)});
            }
            break;
        }
        case Section::VIDEOCAMERA:
        {
            auto args = SplitCommaOrSpaceKeepEmpty(line);
            if (args.size() >= 19)
            {
                NodeNum_t nRef = resolveNode(args[0]);
                NodeNum_t nX = resolveNode(args[1]);
                NodeNum_t nY = resolveNode(args[2]);
                if (nRef != NODENUM_INVALID && nX != NODENUM_INVALID && nY != NODENUM_INVALID)
                {
                    VideoCameraDef vc;
                    vc.refNode = nRef;
                    vc.xNode = nX;
                    vc.yNode = nY;
                    vc.altRefNode = (args[3] == "-1" || args[3].empty()) ? NODENUM_INVALID : resolveNode(args[3]);
                    vc.altOrientNode = (args[4] == "-1" || args[4].empty()) ? NODENUM_INVALID : resolveNode(args[4]);
                    vc.offset = Vector3(ParseFloat(args[5], 0.0f), ParseFloat(args[6], 0.0f), ParseFloat(args[7], 0.0f));
                    vc.rotDeg = Vector3(ParseFloat(args[8], 0.0f), ParseFloat(args[9], 0.0f), ParseFloat(args[10], 0.0f));
                    vc.fov = Math::Clamp(ParseFloat(args[11], 60.0f), 15.0f, 120.0f);
                    vc.texWidth = std::clamp(ParseInt(args[12], 256), 32, 1024);
                    vc.texHeight = std::clamp(ParseInt(args[13], 256), 32, 1024);
                    vc.minClip = std::max(0.05f, ParseFloat(args[14], 0.1f));
                    vc.maxClip = std::max(vc.minClip + 5.0f, ParseFloat(args[15], 120.0f));
                    vc.role = ParseInt(args[16], -1);
                    vc.mode = ParseInt(args[17], -2);
                    vc.materialName = args[18];
                    StringUtil::trim(vc.materialName);
                    if (!vc.materialName.empty())
                        ar_videocameras.push_back(std::move(vc));
                }
            }
            break;
        }
        default:
            break;
        }
    }

    if (ar_num_nodes == 0) return false;

    // Upstream RoR (ActorSpawnerFlow.cpp:154): old-format exhaust defined by 'x' (emitter) & 'y' (direction) flags in `nodes`
    if (ar_exhaust_pos_node != NODENUM_INVALID && ar_exhaust_dir_node != NODENUM_INVALID &&
        ar_exhaust_pos_node != ar_exhaust_dir_node)
    {
        bool dup = false;
        for (const auto& ex : ar_exhausts)
        {
            if (ex.emitterNode == ar_exhaust_pos_node && ex.directionNode == ar_exhaust_dir_node)
            {
                dup = true;
                break;
            }
        }
        if (!dup)
        {
            ExhaustDef legacyEx;
            legacyEx.emitterNode = ar_exhaust_pos_node;
            legacyEx.directionNode = ar_exhaust_dir_node;
            legacyEx.materialName = "default";
            legacyEx.isOldFormat = true;
            ar_exhausts.push_back(std::move(legacyEx));
        }
    }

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

        // Authentic upstream RoR (ActorSpawner::CreateFlexBodyWheelVisuals, line 5368):
        // flexbodywheels ALWAYS disable the procedural tire band with builtin "tracks/trans"
        // and render the deformable 3D tire mesh (dw.tyre_mesh) as a FlexBody bound to the wheel nodes!
        const std::string effBandMat = (dw.type == 4) ? std::string("tracks/trans") : dw.band_material;

        // Upstream ActorSpawner::AddWheelBeam (line 5423) & AddBeam (line 4008) keep UNSCALED breaking_threshold
        if (dw.type == 1 || dw.type == 4)
        {
            BuildDualRingWheelNodesAndBeams(
                ar_num_wheels,
                (dw.type == 4),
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
                dw.bd.spring,
                dw.bd.damp,
                static_cast<WheelPropulsion>(Math::Clamp(dw.propulsion, 0, 2)),
                static_cast<WheelBraking>(Math::Clamp(dw.braking, 0, 4)),
                dw.nd.friction,
                dw.nd.volume,
                dw.nd.surface,
                dw.bd.GetScaledDeform(),
                dw.bd.breaking,
                dw.bd.plastic_coef,
                dw.rim_reverse,
                dw.rim_mesh,
                effBandMat);
        }
        else
        {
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
                dw.bd.breaking,
                dw.bd.plastic_coef,
                dw.rim_reverse,
                dw.rim_mesh,
                effBandMat,
                (dw.type == 3) ? 0.15f : 0.0f);
        }

        if (dw.type == 4 && !dw.tyre_mesh.empty() && dw.tyre_mesh != "-" && dw.tyre_mesh != "none")
        {
            const wheel_t& builtWh = ar_wheels[ar_num_wheels];
            const int totalWheelNodes = builtWh.wh_num_nodes + builtWh.wh_num_rim_nodes;
            if (builtWh.wh_base_node_idx >= 0 && totalWheelNodes >= 6)
            {
                FlexBodyDef fb;
                fb.refNode = static_cast<NodeNum_t>(builtWh.wh_base_node_idx);
                fb.xNode = a1;
                fb.yNode = a2;
                fb.offset = Vector3(0.5f, 0.5f, 0.0f);
                fb.rotDeg = Vector3::ZERO;
                fb.meshName = dw.tyre_mesh;
                fb.forsetNodes.reserve(static_cast<size_t>(totalWheelNodes));
                for (int ni = 0; ni < totalWheelNodes; ++ni)
                    fb.forsetNodes.push_back(static_cast<NodeNum_t>(builtWh.wh_base_node_idx + ni));
                ar_flexbody_defs.push_back(std::move(fb));
            }
        }

        ar_num_wheels++;
    }

    // Commit wheeldetachers (upstream ActorSpawner::ProcessWheelDetacher)
    for (const auto& wd : deferredWheelDetachers)
    {
        if (wd.wd_wheel_id >= 0 && wd.wd_wheel_id < ar_num_wheels)
            ar_wheeldetachers.push_back(wd);
    }

    // Re-bind beam_t::shock pointers after all shocks are loaded (guards against vector reallocation on >512 shocks)
    ar_shocks = ar_shocks_storage.data();
    ar_num_shocks = static_cast<int>(ar_shocks_storage.size());
    for (size_t si = 0; si < ar_shocks_storage.size(); ++si)
    {
        int bid = ar_shocks_storage[si].beamid;
        if (bid >= 0 && bid < static_cast<int>(ar_beams_storage.size()))
            ar_beams_storage[bid].shock = &ar_shocks_storage[si];
    }

    // Resolve deferred FlexBodies & Props AFTER wheels are built so flexbody tires referencing
    // generated wheel nodes (e.g. Gavril MV4 mv4tireF.mesh on nodes 375..486) resolve cleanly!
    for (const auto& dfb : deferredFlexBodies)
    {
        FlexBodyDef fb;
        fb.refNode = resolveNode(dfb.refStr);
        fb.xNode = resolveNode(dfb.xStr);
        fb.yNode = resolveNode(dfb.yStr);
        fb.offset = dfb.offset;
        fb.rotDeg = dfb.rotDeg;
        fb.meshName = dfb.meshName;
        for (const auto& fline : dfb.forsetLines)
        {
            auto toks = SplitArgs(fline);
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
                            if (nid == NODENUM_INVALID && id < ar_num_nodes)
                                nid = static_cast<NodeNum_t>(id);
                            if (nid == NODENUM_INVALID) continue;
                            if (!excluding) fb.forsetNodes.push_back(nid);
                            else fb.forsetNodes.erase(std::remove(fb.forsetNodes.begin(), fb.forsetNodes.end(), nid), fb.forsetNodes.end());
                        }
                    }
                }
                else
                {
                    NodeNum_t nid = resolveNode(tok);
                    if (nid == NODENUM_INVALID)
                    {
                        int id = ParseInt(tok, -1);
                        if (id >= 0 && id < ar_num_nodes)
                            nid = static_cast<NodeNum_t>(id);
                    }
                    if (nid != NODENUM_INVALID)
                    {
                        if (!excluding) fb.forsetNodes.push_back(nid);
                        else fb.forsetNodes.erase(std::remove(fb.forsetNodes.begin(), fb.forsetNodes.end(), nid), fb.forsetNodes.end());
                    }
                }
            }
        }
        // Fallback for wheel-node indices that weren't in explicit m_node_id_to_index
        if (fb.refNode == NODENUM_INVALID) { int id = ParseInt(dfb.refStr, -1); if (id >= 0 && id < ar_num_nodes) fb.refNode = static_cast<NodeNum_t>(id); }
        if (fb.xNode == NODENUM_INVALID)   { int id = ParseInt(dfb.xStr, -1);   if (id >= 0 && id < ar_num_nodes) fb.xNode = static_cast<NodeNum_t>(id); }
        if (fb.yNode == NODENUM_INVALID)   { int id = ParseInt(dfb.yStr, -1);   if (id >= 0 && id < ar_num_nodes) fb.yNode = static_cast<NodeNum_t>(id); }
        if (fb.refNode != NODENUM_INVALID && fb.xNode != NODENUM_INVALID && fb.yNode != NODENUM_INVALID)
            ar_flexbody_defs.push_back(std::move(fb));
    }

    for (const auto& dp : deferredProps)
    {
        PropDef pd;
        pd.refNode = resolveNode(dp.refStr);
        pd.xNode = resolveNode(dp.xStr);
        pd.yNode = resolveNode(dp.yStr);
        if (pd.refNode == NODENUM_INVALID) { int id = ParseInt(dp.refStr, -1); if (id >= 0 && id < ar_num_nodes) pd.refNode = static_cast<NodeNum_t>(id); }
        if (pd.xNode == NODENUM_INVALID)   { int id = ParseInt(dp.xStr, -1);   if (id >= 0 && id < ar_num_nodes) pd.xNode = static_cast<NodeNum_t>(id); }
        if (pd.yNode == NODENUM_INVALID)   { int id = ParseInt(dp.yStr, -1);   if (id >= 0 && id < ar_num_nodes) pd.yNode = static_cast<NodeNum_t>(id); }
        if (pd.refNode == NODENUM_INVALID || pd.xNode == NODENUM_INVALID || pd.yNode == NODENUM_INVALID)
            continue;
        pd.offset = dp.offset;
        pd.rotDeg = dp.rotDeg;
        pd.meshName = dp.meshName;
        pd.isSteeringWheel = dp.isSteeringWheel;
        pd.steerMeshName = dp.steerMeshName;
        pd.steerOffset = dp.steerOffset;
        pd.steerMaxAngle = dp.steerMaxAngle;
        ar_prop_defs.push_back(std::move(pd));
        ar_prop_anims.push_back(dp.anims);
    }

    // Apply fixes
    for (NodeNum_t nid : fixedNodes)
    {
        if (nid >= 0 && nid < ar_num_nodes)
            ar_nodes_storage[nid].nd_immovable = true;
    }

    // Record baseline tyre beam stiffnesses & exact rim-collapsed target lengths for live TyrePressure, Punctures & Shredding
    m_wheel_beam_base_k.clear();
    m_wheel_tyre_beams.clear();
    ar_wheel_base_friction.assign(static_cast<size_t>(std::max(0, ar_num_wheels)), 1.0f);
    std::vector<int> nodeToWheel(static_cast<size_t>(std::max(0, ar_num_nodes)), -1);
    for (int w = 0; w < ar_num_wheels; ++w)
    {
        const wheel_t& wh = ar_wheels[w];
        if (wh.wh_num_nodes > 0 && wh.wh_nodes[0])
            ar_wheel_base_friction[static_cast<size_t>(w)] = wh.wh_nodes[0]->friction_coef;
        for (int k = 0; k < wh.wh_num_nodes; ++k)
            if (wh.wh_nodes[k] && wh.wh_nodes[k]->pos >= 0 && wh.wh_nodes[k]->pos < ar_num_nodes)
                nodeToWheel[static_cast<size_t>(wh.wh_nodes[k]->pos)] = w;
        for (int k = 0; k < wh.wh_num_rim_nodes; ++k)
            if (wh.wh_rim_nodes[k] && wh.wh_rim_nodes[k]->pos >= 0 && wh.wh_rim_nodes[k]->pos < ar_num_nodes)
                nodeToWheel[static_cast<size_t>(wh.wh_rim_nodes[k]->pos)] = w;
    }
    auto projectToRimPos = [&](const node_t* nd, int wi) -> Vector3
    {
        if (!nd || !nd->nd_tyre_node || wi < 0 || wi >= ar_num_wheels)
            return nd ? nd->RelPosition : Vector3::ZERO;
        const wheel_t& wh = ar_wheels[wi];
        if (!wh.wh_axis_node_0 || !wh.wh_axis_node_1 || wh.wh_radius <= 0.05f)
            return nd->RelPosition;
        const Vector3 a0 = wh.wh_axis_node_0->RelPosition;
        Vector3 ax = wh.wh_axis_node_1->RelPosition - a0;
        if (ax.normalise() < 1e-4f)
            return nd->RelPosition;
        const Vector3 rel = nd->RelPosition - a0;
        const float along = rel.dotProduct(ax);
        const Vector3 radVec = rel - ax * along;
        const float curR = radVec.length();
        if (curR < 1e-4f)
            return nd->RelPosition;
        const float rawRimR = (wh.wh_rim_radius > 0.04f && wh.wh_rim_radius < wh.wh_radius * 0.94f)
            ? wh.wh_rim_radius : (wh.wh_radius * 0.66f);
        const float targetR = Math::Clamp(rawRimR, 0.08f, wh.wh_radius * 0.86f);
        return a0 + ax * along + radVec * (targetR / curR);
    };
    for (int bi = 0; bi < ar_num_beams; ++bi)
    {
        const beam_t& b = ar_beams_storage[bi];
        if (b.p1 && b.p2 && (b.p1->nd_tyre_node || b.p2->nd_tyre_node))
        {
            m_wheel_beam_base_k.push_back({bi, b.k});
            int wi = (b.p1->nd_tyre_node && b.p1->pos >= 0 && b.p1->pos < ar_num_nodes)
                ? nodeToWheel[static_cast<size_t>(b.p1->pos)]
                : ((b.p2->pos >= 0 && b.p2->pos < ar_num_nodes) ? nodeToWheel[static_cast<size_t>(b.p2->pos)] : -1);
            if (wi >= 0)
            {
                // Radial spoke connects a tyre tread node to a non-tyre axis/rim node
                const bool radial = (b.p1->nd_tyre_node != b.p2->nd_tyre_node);
                const float rimL = std::max(0.01f, projectToRimPos(b.p1, wi).distance(projectToRimPos(b.p2, wi)));
                m_wheel_tyre_beams.push_back({bi, wi, b.k, b.d, b.L, rimL, radial});
            }
        }
    }
    const bool isHeavyTruckInit = (ar_engine && ar_engine->getEngineType() == 't') || (ar_total_mass > 4800.0f);
    ar_tyre_pressure = isHeavyTruckInit ? 75.0f : 34.0f;
    ar_wheel_pressure.assign(static_cast<size_t>(std::max(0, ar_num_wheels)), ar_tyre_pressure);
    ar_wheel_punctured.assign(static_cast<size_t>(std::max(0, ar_num_wheels)), false);
    ar_wheel_shredded.assign(static_cast<size_t>(std::max(0, ar_num_wheels)), false);
    ar_wheel_deflation.assign(static_cast<size_t>(std::max(0, ar_num_wheels)), 0.0f);
    ar_wheel_heat_timer.assign(static_cast<size_t>(std::max(0, ar_num_wheels)), 0.0f);
    ar_wheel_flat_run_timer.assign(static_cast<size_t>(std::max(0, ar_num_wheels)), 0.0f);
    ar_puncture_event_count = 0;
    ar_last_punctured_wheel = -1;
    ar_cc_integral = 0.0f;
    m_user_throttle = 0.0f;

    // Resolve deferred fusedrag now that all nodes exist and ar_nodes_storage is finalized
    if (!deferredFusedrags.empty())
    {
        float yMin = std::numeric_limits<float>::max(), yMax = std::numeric_limits<float>::lowest();
        float zMin = std::numeric_limits<float>::max(), zMax = std::numeric_limits<float>::lowest();
        for (int i = 0; i < ar_num_nodes; ++i)
        {
            if (ar_nodes_storage[i].nd_tyre_node) continue;
            yMin = std::min(yMin, ar_nodes_spawn_offsets[i].y);
            yMax = std::max(yMax, ar_nodes_spawn_offsets[i].y);
            zMin = std::min(zMin, ar_nodes_spawn_offsets[i].z);
            zMax = std::max(zMax, ar_nodes_spawn_offsets[i].z);
        }
        for (const auto& df : deferredFusedrags)
        {
            NodeNum_t fn = resolveNode(df.front_node);
            NodeNum_t rn = resolveNode(df.rear_node);
            if (fn == NODENUM_INVALID) continue;
            if (rn == NODENUM_INVALID) rn = fn;
            m_fusealge_front = &ar_nodes_storage[fn];
            m_fusealge_back = &ar_nodes_storage[rn];
            if (df.autocalc)
                m_fusealge_width = std::max(0.0f, (zMax - zMin) * (yMax - yMin) * df.area_coef);
            else
                m_fusealge_width = df.width;
            m_has_fusedrag = true;
        }
    }

    // Resolve deferred Rotators / Rotators2 (exact upstream ActorSpawner::ProcessRotator/2)
    for (const auto& dr : deferredRotators)
    {
        NodeNum_t ax1 = resolveNode(dr.axis1);
        NodeNum_t ax2 = resolveNode(dr.axis2);
        if (ax1 == NODENUM_INVALID || ax2 == NODENUM_INVALID || ax1 == ax2) continue;
        rotator_t r;
        r.axis1 = ax1;
        r.axis2 = ax2;
        bool valid = true;
        for (int k = 0; k < 4; ++k)
        {
            r.nodes1[k] = resolveNode(dr.nodes1[k]);
            r.nodes2[k] = resolveNode(dr.nodes2[k]);
            if (r.nodes1[k] == NODENUM_INVALID || r.nodes2[k] == NODENUM_INVALID)
            {
                valid = false;
                break;
            }
        }
        if (!valid) continue;
        r.angle = 0.0f;
        r.rate = dr.rate;
        r.force = dr.force;
        r.tolerance = dr.tolerance;
        r.engine_coupling = dr.engineCoupling;
        r.needs_engine = dr.needsEngine;
        int rotIdx = static_cast<int>(ar_rotators_storage.size());
        ar_rotators_storage.push_back(r);
        if (dr.keyLeft >= 1 && dr.keyLeft <= MAX_COMMANDS)
        {
            ar_command_key[dr.keyLeft].rotators.push_back(-(rotIdx + 1));
            if (ar_command_key[dr.keyLeft].description.empty())
                ar_command_key[dr.keyLeft].description = dr.description.empty() ? "Rotate_Left/Right" : dr.description;
        }
        if (dr.keyRight >= 1 && dr.keyRight <= MAX_COMMANDS)
        {
            ar_command_key[dr.keyRight].rotators.push_back(rotIdx + 1);
            if (ar_command_key[dr.keyRight].description.empty())
                ar_command_key[dr.keyRight].description = dr.description.empty() ? "Rotate_Left/Right" : dr.description;
        }
        if (dr.keyLeft >= 1 && dr.keyLeft <= MAX_COMMANDS && dr.keyRight >= 1 && dr.keyRight <= MAX_COMMANDS)
        {
            CommandPairInfo cp;
            cp.shortKey = dr.keyLeft;
            cp.longKey = dr.keyRight;
            cp.description = dr.description.empty() ? "Rotate" : dr.description;
            cp.isRotator = true;
            cp.rotatorIndex = rotIdx;
            ar_command_pairs.push_back(std::move(cp));
        }
        m_has_command_beams = true;
    }
    ar_num_rotators = static_cast<int>(ar_rotators_storage.size());
    ar_rotators = ar_rotators_storage.empty() ? nullptr : ar_rotators_storage.data();

    // Engine initialization (authentic RoR actor type: .machine -> MACHINE for 2x hydraulic speed!)
    std::string lowFn = ar_filename;
    StringUtil::toLowerCase(lowFn);
    const bool isMachineFile = (lowFn.size() >= 8 && lowFn.compare(lowFn.size() - 8, 8, ".machine") == 0);
    ar_driveable = hasEngine ? (isMachineFile ? MACHINE : TRUCK) : NOT_DRIVEABLE;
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
    else
    {
        // Trailers spawn with parking brakes engaged until coupled to a truck
        ar_parking_brake = true;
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
    std::vector<int> axleIndices(deferredAxles.size(), -2);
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
        if (w1 >= 0 && w2 >= 0 && w1 != w2 && m_num_wheel_diffs < MAX_WHEELS)
        {
            auto* diff = new Differential();
            diff->di_idx_1 = w1;
            diff->di_idx_2 = w2;
            AddDiffModes(*diff, deferredAxleOpts[ai], false);
            axleIndices[ai] = m_num_wheel_diffs;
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
    // Transfer cases and inter-axle links reference the authored axle order.
    auto resolveAxle = [&](int id) {
        if (id == -1) return -1;
        return id >= 0 && static_cast<size_t>(id) < axleIndices.size() ? axleIndices[id] : -2;
    };
    for (auto& tc : transferCases)
    {
        tc.tr_ax_1 = resolveAxle(tc.tr_ax_1);
        tc.tr_ax_2 = resolveAxle(tc.tr_ax_2);
        if (tc.tr_ax_1 < 0 || tc.tr_ax_1 >= m_num_wheel_diffs || tc.tr_ax_2 < -1 ||
            tc.tr_ax_2 >= m_num_wheel_diffs || tc.tr_ax_1 == tc.tr_ax_2 || (tc.tr_ax_2 < 0 && !tc.tr_2wd))
            continue;
        m_transfer_case = std::make_unique<TransferCase>(tc);
    }
    const auto isTransferPair = [&](int a, int b) {
        return m_transfer_case && ((m_transfer_case->tr_ax_1 == a && m_transfer_case->tr_ax_2 == b) ||
                                   (m_transfer_case->tr_ax_1 == b && m_transfer_case->tr_ax_2 == a));
    };
    const bool hasCoupling = m_transfer_case && m_transfer_case->tr_ax_2 >= 0;
    for (auto& link : interAxles)
    {
        link.primary = resolveAxle(link.primary);
        link.secondary = resolveAxle(link.secondary);
        if (link.primary < 0 || link.primary >= m_num_wheel_diffs || link.secondary < 0 ||
            link.secondary >= m_num_wheel_diffs || link.primary == link.secondary || isTransferPair(link.primary, link.secondary) ||
            m_num_axle_diffs >= MAX_WHEELS - int(hasCoupling)) continue;
        auto* diff = new Differential();
        diff->di_idx_1 = link.primary;
        diff->di_idx_2 = link.secondary;
        AddDiffModes(*diff, link.options, true);
        m_axle_diffs[m_num_axle_diffs++] = diff;
    }
    if (m_num_axle_diffs == 0)
    {
        for (int i = 1; i < m_num_wheel_diffs; i++)
        {
            if (isTransferPair(i - 1, i)) continue;
            auto* diff = new Differential();
            diff->di_idx_1 = i - 1;
            diff->di_idx_2 = i;
            diff->AddDifferentialType(m_has_axles_section ? LOCKED_DIFF : VISCOUS_DIFF);
            m_axle_diffs[m_num_axle_diffs++] = diff;
        }
    }
    if (hasCoupling)
    {
        auto* coupling = new Differential();
        coupling->di_idx_1 = m_transfer_case->tr_ax_1;
        coupling->di_idx_2 = m_transfer_case->tr_ax_2;
        coupling->AddDifferentialType(LOCKED_DIFF);
        m_axle_diffs[m_num_axle_diffs++] = coupling;
    }
    if (m_transfer_case)
    {
        m_transfer_case->tr_4wd_mode = !m_transfer_case->tr_2wd;
        ApplyTransferDrive();
    }

    // Camera nodes
    ar_main_camera_node_pos = (ar_camera_node_pos[0] != NODENUM_INVALID) ? ar_camera_node_pos[0] : 0;
    ar_main_camera_node_dir = (ar_camera_node_dir[0] != NODENUM_INVALID) ? ar_camera_node_dir[0] : 0;
    ar_main_camera_node_roll = (ar_camera_node_roll[0] != NODENUM_INVALID) ? ar_camera_node_roll[0] : 0;
    if (ar_num_cameras == 0 || ar_main_camera_node_dir == ar_main_camera_node_pos || ar_main_camera_node_dir == NODENUM_INVALID)
    {
        // Generic fallback for trailers/loads without a `cameras` section:
        // pick frontmost (-X) and rearmost (+X) chassis nodes + lateral roll node so GetDirection() = -X and GetUp() = +Y!
        NodeNum_t frontNode = 0;
        NodeNum_t rearNode = 0;
        float bestFrontScore = 1e9f;
        float bestRearScore = -1e9f;
        for (int i = 0; i < ar_num_nodes; ++i)
        {
            if (ar_nodes[i].nd_tyre_node || ar_nodes[i].nd_cinecam_node) continue;
            const Vector3& p = ar_nodes_spawn_offsets[static_cast<size_t>(i)];
            float fScore = p.x + std::fabs(p.z) * 0.15f;
            float rScore = p.x - std::fabs(p.z) * 0.15f;
            if (fScore < bestFrontScore) { bestFrontScore = fScore; frontNode = static_cast<NodeNum_t>(i); }
            if (rScore > bestRearScore) { bestRearScore = rScore; rearNode = static_cast<NodeNum_t>(i); }
        }
        if (frontNode != rearNode)
        {
            ar_main_camera_node_pos = frontNode;
            ar_main_camera_node_dir = rearNode;
            const Vector3& fp = ar_nodes_spawn_offsets[static_cast<size_t>(frontNode)];
            NodeNum_t rollNode = frontNode;
            float bestRollDist = 1e9f;
            for (int i = 0; i < ar_num_nodes; ++i)
            {
                if (i == frontNode || i == rearNode || ar_nodes[i].nd_tyre_node || ar_nodes[i].nd_cinecam_node) continue;
                const Vector3& p = ar_nodes_spawn_offsets[static_cast<size_t>(i)];
                if (std::fabs(p.z - fp.z) < 0.35f) continue;
                float dx = p.x - fp.x;
                float dy = p.y - fp.y;
                float sc = dx * dx + dy * dy * 4.0f;
                if (sc < bestRollDist) { bestRollDist = sc; rollNode = static_cast<NodeNum_t>(i); }
            }
            ar_main_camera_node_roll = rollNode;
            ar_main_camera_dir_corr = Quaternion::IDENTITY;
        }
        else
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
    }

    // Both handednesses occur in vehicle definitions. Resolve once in the rest pose
    // so the signed up vector continues to follow the chassis through an inversion.
    const auto& ref = ar_nodes_spawn_offsets[ar_main_camera_node_pos];
    const auto restFront = ref - ar_nodes_spawn_offsets[ar_main_camera_node_dir];
    const auto restSide = ref - ar_nodes_spawn_offsets[ar_main_camera_node_roll];
    ar_camera_up_sign = restFront.crossProduct(restSide).y < 0.f ? -1.f : 1.f;

    // Build generic inter-vehicle couplers (5th wheel, rear hitch, kingpin, drawbar eye, rear towbar)
    {
        float minX = 1e9f, maxX = -1e9f, minY = 1e9f, maxY = -1e9f;
        for (int i = 0; i < ar_num_nodes; ++i)
        {
            const Vector3& p = ar_nodes_spawn_offsets[static_cast<size_t>(i)];
            if (p.y < minY) minY = p.y;
            if (p.y > maxY) maxY = p.y;
            if (!ar_nodes[i].nd_tyre_node && !ar_nodes[i].nd_cinecam_node)
            {
                if (p.x < minX) minX = p.x;
                if (p.x > maxX) maxX = p.x;
            }
        }

        // 1. Explicit RoR `h` flag / `hooks` section nodes (e.g. cranes, Scania 5th wheel, Scania Rigid rear pintle hitch)
        for (NodeNum_t hn : hookNodes)
        {
            if (hn == NODENUM_INVALID || hn >= ar_num_nodes) continue;
            bool hasHookDef = false;
            for (const auto& hd : ar_hooks)
            {
                if (hd.node == hn) { hasHookDef = true; break; }
            }
            if (!hasHookDef)
            {
                HookDef hd;
                hd.node = hn;
                hd.fromHooksSection = false;
                ar_hooks.push_back(hd);
            }
            const Vector3& hp = ar_nodes_spawn_offsets[static_cast<size_t>(hn)];
            const float hAboveGround = hp.y - minY;
            CouplerDef cd;
            cd.nodeA = hn;
            cd.nodeB = NODENUM_INVALID;
            cd.isHook = true;
            cd.isPin = false;
            cd.lockRange = 1.65f;
            if (hp.x >= maxX - 1.35f && hAboveGround < 0.95f)
                cd.label = "Rear Hitch";
            else if (hAboveGround >= 0.80f)
                cd.label = "Fifth Wheel";
            else
                cd.label = "Hitch Hook";
            ar_couplers.push_back(cd);
        }

        // 2. Engine-less trailers: generically discover front Kingpin / Drawbar Hitch + Rear Towbar for road-trains!
        if (!hasEngine)
        {
            // Front centerline hitch node (kingpin on semi-trailer OR drawbar eye on drawbar trailer)
            NodeNum_t frontPin = NODENUM_INVALID;
            float bestFrontX = 1e9f;
            for (int i = 0; i < ar_num_nodes; ++i)
            {
                if (ar_nodes[i].nd_tyre_node || ar_nodes[i].nd_cinecam_node) continue;
                const Vector3& p = ar_nodes_spawn_offsets[static_cast<size_t>(i)];
                const float h = p.y - minY;
                if (std::fabs(p.z) <= 0.15f && h >= 0.25f && h <= 1.65f)
                {
                    if (p.x < bestFrontX)
                    {
                        bestFrontX = p.x;
                        frontPin = static_cast<NodeNum_t>(i);
                    }
                }
            }
            if (frontPin != NODENUM_INVALID)
            {
                const Vector3& fp = ar_nodes_spawn_offsets[static_cast<size_t>(frontPin)];
                const float h = fp.y - minY;
                CouplerDef cd;
                cd.nodeA = frontPin;
                cd.nodeB = NODENUM_INVALID;
                cd.isHook = true;
                cd.isPin = true;
                cd.lockRange = 1.65f;
                cd.label = (h >= 0.95f) ? "Kingpin" : "Drawbar Hitch";
                ar_couplers.push_back(cd);
            }

            // Rear Towbar (either rear centerline node OR symmetric lower rear bumper pair midpoint!)
            NodeNum_t rearCenter = NODENUM_INVALID;
            float bestRearX = -1e9f;
            for (int i = 0; i < ar_num_nodes; ++i)
            {
                if (i == frontPin || ar_nodes[i].nd_tyre_node || ar_nodes[i].nd_cinecam_node) continue;
                const Vector3& p = ar_nodes_spawn_offsets[static_cast<size_t>(i)];
                const float h = p.y - minY;
                if (p.x >= maxX - 0.45f && std::fabs(p.z) <= 0.15f && h >= 0.25f && h <= 1.05f)
                {
                    if (p.x > bestRearX)
                    {
                        bestRearX = p.x;
                        rearCenter = static_cast<NodeNum_t>(i);
                    }
                }
            }
            if (rearCenter != NODENUM_INVALID)
            {
                CouplerDef cd;
                cd.nodeA = rearCenter;
                cd.nodeB = NODENUM_INVALID;
                cd.isHook = true;
                cd.isPin = true;
                cd.lockRange = 1.65f;
                cd.label = "Rear Towbar";
                ar_couplers.push_back(cd);
            }
            else
            {
                NodeNum_t pairA = NODENUM_INVALID, pairB = NODENUM_INVALID;
                float bestPairScore = 1e9f;
                for (int i = 0; i < ar_num_nodes; ++i)
                {
                    if (ar_nodes[i].nd_tyre_node || ar_nodes[i].nd_cinecam_node) continue;
                    const Vector3& pi = ar_nodes_spawn_offsets[static_cast<size_t>(i)];
                    const float hi = pi.y - minY;
                    if (pi.x < maxX - 0.45f || pi.z <= 0.12f || hi < 0.25f || hi > 1.05f) continue;
                    for (int j = 0; j < ar_num_nodes; ++j)
                    {
                        if (j == i || ar_nodes[j].nd_tyre_node || ar_nodes[j].nd_cinecam_node) continue;
                        const Vector3& pj = ar_nodes_spawn_offsets[static_cast<size_t>(j)];
                        if (pj.z >= -0.12f) continue;
                        if (std::fabs(pi.x - pj.x) < 0.25f && std::fabs(pi.y - pj.y) < 0.25f && std::fabs(pi.z + pj.z) < 0.25f)
                        {
                            float score = pi.z + (maxX - pi.x) * 2.0f;
                            if (score < bestPairScore)
                            {
                                bestPairScore = score;
                                pairA = static_cast<NodeNum_t>(i);
                                pairB = static_cast<NodeNum_t>(j);
                            }
                        }
                    }
                }
                if (pairA != NODENUM_INVALID && pairB != NODENUM_INVALID)
                {
                    CouplerDef cd;
                    cd.nodeA = pairA;
                    cd.nodeB = pairB;
                    cd.isHook = true;
                    cd.isPin = true;
                    cd.lockRange = 1.65f;
                    cd.label = "Rear Towbar";
                    ar_couplers.push_back(cd);
                }
            }
        }
    }

    // Synthesize exact 3D convex-hull collision faces for .load props that ship without a submesh/cab section
    // (e.g. 500kva_gen.load, concrete-form1..3.load, inline4.load, catamaran54.load) so vehicles collide cleanly!
    if (ar_driveable == NOT_DRIVEABLE && ar_num_wheels == 0 && ar_num_collcabs == 0 && ar_num_nodes >= 4)
    {
        std::vector<int> hullPts;
        hullPts.reserve(ar_num_nodes);
        for (int i = 0; i < ar_num_nodes; ++i)
        {
            if (ar_nodes[i].nd_no_ground_contact) continue;
            bool dup = false;
            for (int prev : hullPts)
            {
                if (ar_nodes[i].AbsPosition.squaredDistance(ar_nodes[prev].AbsPosition) < 1e-4f)
                {
                    dup = true;
                    break;
                }
            }
            if (!dup) hullPts.push_back(i);
        }

        const int np = static_cast<int>(hullPts.size());
        if (np >= 4 && np <= 96)
        {
            // Clean O(N^4) exact 3D convex hull (np <= 64 on all loads -> < 0.2ms once at spawn!)
            // with deterministic planar face fan triangulation so box faces get exact 2 triangles each.
            struct HullPlane { Vector3 n; float d; std::vector<int> verts; };
            std::vector<HullPlane> planes;
            Vector3 centroid = Vector3::ZERO;
            for (int id : hullPts) centroid += ar_nodes[id].AbsPosition;
            centroid /= static_cast<float>(np);

            for (int a = 0; a < np; ++a)
            {
                const Vector3& pa = ar_nodes[hullPts[a]].AbsPosition;
                for (int b = a + 1; b < np; ++b)
                {
                    const Vector3& pb = ar_nodes[hullPts[b]].AbsPosition;
                    const Vector3 e1 = pb - pa;
                    for (int c = b + 1; c < np; ++c)
                    {
                        const Vector3& pc = ar_nodes[hullPts[c]].AbsPosition;
                        Vector3 n = e1.crossProduct(pc - pa);
                        const float nlen = n.length();
                        if (nlen < 1e-5f) continue;
                        n /= nlen;
                        if (n.dotProduct(pa - centroid) < 0.0f) n = -n;
                        const float d = n.dotProduct(pa);

                        bool isHullFace = true;
                        for (int k = 0; k < np; ++k)
                        {
                            if (k == a || k == b || k == c) continue;
                            if (n.dotProduct(ar_nodes[hullPts[k]].AbsPosition) > d + 0.015f)
                            {
                                isHullFace = false;
                                break;
                            }
                        }
                        if (!isHullFace) continue;

                        bool dupPlane = false;
                        for (const auto& hp : planes)
                        {
                            if (hp.n.dotProduct(n) > 0.998f && std::fabs(hp.d - d) < 0.025f)
                            {
                                dupPlane = true;
                                break;
                            }
                        }
                        if (dupPlane) continue;

                        HullPlane hp;
                        hp.n = n;
                        hp.d = d;
                        for (int k = 0; k < np; ++k)
                        {
                            if (std::fabs(n.dotProduct(ar_nodes[hullPts[k]].AbsPosition) - d) <= 0.025f)
                                hp.verts.push_back(hullPts[k]);
                        }
                        if (hp.verts.size() >= 3)
                            planes.push_back(std::move(hp));
                    }
                }
            }

            for (auto& hp : planes)
            {
                Vector3 fc = Vector3::ZERO;
                for (int vid : hp.verts) fc += ar_nodes[vid].AbsPosition;
                fc /= static_cast<float>(hp.verts.size());

                Vector3 uAxis = (std::fabs(hp.n.y) < 0.9f) ? Vector3::UNIT_Y.crossProduct(hp.n) : Vector3::UNIT_X.crossProduct(hp.n);
                uAxis.normalise();
                Vector3 vAxis = hp.n.crossProduct(uAxis);

                std::sort(hp.verts.begin(), hp.verts.end(), [&](int i1, int i2) {
                    Vector3 d1 = ar_nodes[i1].AbsPosition - fc;
                    Vector3 d2 = ar_nodes[i2].AbsPosition - fc;
                    return std::atan2(d1.dotProduct(vAxis), d1.dotProduct(uAxis)) <
                           std::atan2(d2.dotProduct(vAxis), d2.dotProduct(uAxis));
                });

                for (size_t vi = 1; vi + 1 < hp.verts.size(); ++vi)
                {
                    if (ar_num_cabs >= MAX_CABS || ar_num_collcabs >= MAX_CABS) break;
                    int n0 = hp.verts[0];
                    int n1 = hp.verts[vi];
                    int n2 = hp.verts[vi + 1];
                    ar_cabs[ar_num_cabs * 3 + 0] = n0;
                    ar_cabs[ar_num_cabs * 3 + 1] = n1;
                    ar_cabs[ar_num_cabs * 3 + 2] = n2;
                    ar_collcabs[ar_num_collcabs++] = ar_num_cabs;
                    ar_nodes[n0].nd_cab_node = true;
                    ar_nodes[n1].nd_cab_node = true;
                    ar_nodes[n2].nd_cab_node = true;
                    ar_num_cabs++;
                }
            }
        }
    }

    // Precompute a fixed set of stable chassis nodes for CalculateAveragePosition() so long heavy
    // vehicles (graders, dozers, semis) NEVER jitter forward/backward when nodes flex across a fixed radius!
    ar_chassis_center_nodes.clear();
    if (ar_main_camera_node_pos >= 0 && ar_main_camera_node_pos < ar_num_nodes)
    {
        const Vector3 camRef = ar_nodes[ar_main_camera_node_pos].AbsPosition;
        float maxSpanSq = 0.0f;
        for (int n = 0; n < ar_num_nodes; ++n)
        {
            if (ar_nodes[n].nd_no_ground_contact || ar_nodes[n].nd_tyre_node) continue;
            float d2 = ar_nodes[n].AbsPosition.squaredDistance(camRef);
            if (d2 > maxSpanSq) maxSpanSq = d2;
        }
        const float radius = std::max(4.5f, std::sqrt(maxSpanSq) * 0.55f);
        const float radiusSq = radius * radius;
        for (int n = 0; n < ar_num_nodes; ++n)
        {
            if (ar_nodes[n].nd_no_ground_contact || ar_nodes[n].nd_tyre_node) continue;
            if (ar_nodes[n].AbsPosition.squaredDistance(camRef) <= radiusSq)
                ar_chassis_center_nodes.push_back(static_cast<NodeNum_t>(n));
        }
    }

    // Track the middle of the chassis, including through rollovers and panel separation.
    ar_orbit_nodes = ar_chassis_center_nodes;
    if (!ar_orbit_nodes.empty())
    {
        Vector3 center = Vector3::ZERO;
        for (auto n : ar_orbit_nodes) center += ar_nodes[n].RelPosition;
        center /= float(ar_orbit_nodes.size());
        const size_t count = std::min<size_t>(9, ar_orbit_nodes.size());
        std::partial_sort(ar_orbit_nodes.begin(), ar_orbit_nodes.begin() + count, ar_orbit_nodes.end(),
            [&](NodeNum_t lhs, NodeNum_t rhs) {
                return ar_nodes[lhs].RelPosition.squaredDistance(center) < ar_nodes[rhs].RelPosition.squaredDistance(center);
            });
        ar_orbit_nodes.resize(count);
    }

    if (!ar_cinecam_nodes.empty())
    {
        // Pick the interior driver cinecam: prefer the cinecam closest to the steering wheel prop if present,
        // otherwise pick the first cinecam inside the vehicle width.
        Ogre::Vector3 steerPos = Ogre::Vector3::ZERO;
        bool hasSteer = false;
        for (size_t pi = 0; pi < ar_prop_defs.size(); ++pi)
        {
            const auto& pd = ar_prop_defs[pi];
            bool isSteerProp = pd.isSteeringWheel;
            if (!isSteerProp && pi < ar_prop_anims.size())
            {
                for (const auto& an : ar_prop_anims[pi])
                    if (an.source == "steeringwheel") { isSteerProp = true; break; }
            }
            if (isSteerProp)
            {
                Ogre::Quaternion prot;
                if (ComputeNodeFrameTransform(*this, pd.refNode, pd.xNode, pd.yNode, pd.offset, pd.rotDeg, steerPos, prot))
                {
                    if (pd.isSteeringWheel) steerPos = steerPos + prot * pd.steerOffset;
                    hasSteer = true;
                    break;
                }
            }
        }

        ar_driver_camera = 0;
        if (hasSteer)
        {
            float bestD2 = std::numeric_limits<float>::max();
            for (size_t i = 0; i < ar_cinecam_nodes.size(); ++i)
            {
                NodeNum_t cn = ar_cinecam_nodes[i];
                if (cn < ar_num_nodes)
                {
                    float d2 = ar_nodes[cn].AbsPosition.squaredDistance(steerPos);
                    if (d2 < bestD2)
                    {
                        bestD2 = d2;
                        ar_driver_camera = static_cast<int>(i);
                    }
                }
            }
        }
    }

    // Count contacters, mark contactable nodes (exact upstream ActorSpawner::UpdateCollcabContacterNodes) and build connectivity graph
    for (int i = 0; i < ar_num_collcabs; i++)
    {
        int tmpv = ar_collcabs[i] * 3;
        ar_nodes[ar_cabs[tmpv]].nd_cab_node = true;
        ar_nodes[ar_cabs[tmpv + 1]].nd_cab_node = true;
        ar_nodes[ar_cabs[tmpv + 2]].nd_cab_node = true;
    }
    ar_num_contacters = 0;
    ar_num_contactable_nodes = 0;
    for (int i = 0; i < ar_num_nodes; i++)
    {
        if (ar_nodes[i].nd_contacter)
        {
            ar_num_contacters++;
            ar_num_contactable_nodes++;
        }
        else if (!ar_nodes[i].nd_no_ground_contact &&
                 (ar_nodes[i].nd_cab_node || ar_nodes[i].nd_rim_node || ar_num_collcabs == 0))
        {
            ar_nodes[i].nd_contactable = true;
            ar_num_contactable_nodes++;
        }
    }
    CalcNodeConnectivityGraph();

    if (ar_num_collcabs > 0 && ar_num_contacters > 0)
    {
        m_intra_point_col_detector = std::make_unique<PointColDetector>(this);
    }

    // Snapshot pristine state for SoftReset()
    ar_initial_node_positions.resize(ar_num_nodes);
    ar_initial_node_masses.resize(ar_num_nodes);
    ar_initial_node_no_ground_contact.resize(ar_num_nodes);
    for (int i = 0; i < ar_num_nodes; i++)
    {
        ar_initial_node_positions[i] = spawnRot.Inverse() * ar_nodes[i].RelPosition;
        ar_initial_node_masses[i] = ar_nodes[i].mass;
        ar_initial_node_no_ground_contact[i] = ar_nodes[i].nd_no_ground_contact ? 1 : 0;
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
    InitEngineBayDamageZones();

    // Finalize command pairs: detect contraction-from-rest (e.g. folding doors 0.05..1.0) &
    // generically infer human-readable labels for unnamed command pairs from connected props/slidenodes!
    {
        Vector3 vehCenter = m_avg_node_position;
        Vector3 vehFwd = GetDirection().normalisedCopy();
        if (vehFwd.squaredLength() < 0.01f) vehFwd = Vector3(-1.0f, 0.0f, 0.0f);

        for (auto& cp : ar_command_pairs)
        {
            int contractOnly = 0, extendCount = 0;
            for (const auto& br : cp.beamRefs)
            {
                if (br.swapped) continue;
                if (br.shortBound < 0.99f && br.longBound <= 1.01f) contractOnly++;
                else if (br.longBound > 1.01f) extendCount++;
            }
            cp.contractFromRest = (contractOnly > 0 && extendCount == 0);

            if (cp.description.empty())
            {
                std::vector<NodeNum_t> touchedNodes;
                Vector3 centroid = Vector3::ZERO;
                int ccnt = 0;
                for (int bi : cp.beamIndices)
                {
                    if (bi >= 0 && bi < ar_num_beams && ar_beams[bi].p1 && ar_beams[bi].p2)
                    {
                        touchedNodes.push_back(ar_beams[bi].p1->pos);
                        touchedNodes.push_back(ar_beams[bi].p2->pos);
                        centroid += ar_beams[bi].p1->AbsPosition + ar_beams[bi].p2->AbsPosition;
                        ccnt += 2;
                    }
                }
                if (ccnt > 0) centroid /= static_cast<float>(ccnt);

                auto hasNode = [&](NodeNum_t nid) -> bool {
                    if (std::find(touchedNodes.begin(), touchedNodes.end(), nid) != touchedNodes.end())
                        return true;
                    if (nid >= 0 && nid < static_cast<NodeNum_t>(ar_node_to_node_connections.size()))
                    {
                        for (int nb : ar_node_to_node_connections[static_cast<size_t>(nid)])
                            if (std::find(touchedNodes.begin(), touchedNodes.end(), nb) != touchedNodes.end())
                                return true;
                    }
                    return false;
                };

                bool usesSlide = false;
                for (const auto& sn : ar_slidenodes)
                {
                    if (hasNode(sn.slideNode)) { usesSlide = true; break; }
                }

                bool hasDoorProp = false, hasRampProp = false, hasGateProp = false, hasFeetProp = false;
                for (const auto& pd : ar_prop_defs)
                {
                    if (hasNode(pd.refNode) || hasNode(pd.xNode) || hasNode(pd.yNode))
                    {
                        std::string lm = pd.meshName;
                        StringUtil::toLowerCase(lm);
                        if (lm.find("door") != std::string::npos) hasDoorProp = true;
                        if (lm.find("ramp") != std::string::npos || lm.find("lift") != std::string::npos) hasRampProp = true;
                        if (lm.find("gate") != std::string::npos || lm.find("tail") != std::string::npos) hasGateProp = true;
                        if (lm.find("feet") != std::string::npos || lm.find("leg") != std::string::npos || lm.find("stand") != std::string::npos || lm.find("jack") != std::string::npos) hasFeetProp = true;
                    }
                }

                Vector3 vehRight = vehFwd.crossProduct(Vector3::UNIT_Y);
                if (vehRight.squaredLength() < 0.01f) vehRight = Vector3::UNIT_Z;
                else vehRight.normalise();
                float along = (centroid - vehCenter).dotProduct(vehFwd);
                float lateral = (centroid - vehCenter).dotProduct(vehRight);
                float halfLen = std::max(1.0f, (ar_bounding_box.getMaximum() - ar_bounding_box.getMinimum()).length() * 0.28f);
                if (hasFeetProp)
                {
                    cp.description = "Landing Gear";
                }
                else if (hasDoorProp || usesSlide)
                {
                    if (usesSlide)
                    {
                        if (lateral < -0.25f) cp.description = "Left Side Doors";
                        else if (lateral > 0.25f) cp.description = "Right Side Doors";
                        else cp.description = "Side Folding Doors";
                    }
                    else if (along < -halfLen * 0.65f) cp.description = "Rear Cargo Doors";
                    else if (along > halfLen * 0.55f) cp.description = "Front Doors";
                    else cp.description = "Cargo Doors";
                }
                else if (hasRampProp) cp.description = "Tail Lift / Ramp";
                else if (hasGateProp) cp.description = "Tailgate";
            }
        }
        // Disambiguate any duplicate command descriptions cleanly (e.g. "Left Side Doors 1", "Left Side Doors 2")
        std::unordered_map<std::string, int> nameTotals;
        for (const auto& cp : ar_command_pairs)
            if (!cp.description.empty()) nameTotals[cp.description]++;
        std::unordered_map<std::string, int> nameSeen;
        for (auto& cp : ar_command_pairs)
        {
            if (!cp.description.empty() && nameTotals[cp.description] > 1)
                cp.description += " " + std::to_string(++nameSeen[cp.description]);
        }
    }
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
    const std::string& band_material,
    float max_extension)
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
    wheel.wh_phys_width = axis_length;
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
        if (max_contraction > 0.f && max_extension > 0.001f)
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
        ar_beams_diameter.push_back(DEFAULT_BEAM_DIAMETER);
        ar_beams_visual_cable.push_back(false);
        ar_num_beams = static_cast<int>(ar_beams_storage.size());
        ar_beams = ar_beams_storage.data();
    };

    for (unsigned int i = 0; i < num_rays; i++)
    {
        int out_idx = base_node_index + static_cast<int>(i * 2);
        int in_idx = out_idx + 1;

        addWBeam(a1_pos, out_idx, tyre_spring, tyre_damping, 0.66f, max_extension, BEAM_NORMAL);
        addWBeam(a2_pos, in_idx, tyre_spring, tyre_damping, 0.66f, max_extension, BEAM_NORMAL);
        addWBeam(a2_pos, out_idx, tyre_spring, tyre_damping, -1.0f, -1.0f, BEAM_NORMAL);
        addWBeam(a1_pos, in_idx, tyre_spring, tyre_damping, -1.0f, -1.0f, BEAM_NORMAL);

        int next_out_idx = base_node_index + static_cast<int>(((i + 1) % num_rays) * 2);
        int next_in_idx = next_out_idx + 1;

        addWBeam(out_idx, in_idx, rim_spring, rim_damping, -1.0f, -1.0f, BEAM_NORMAL);
        addWBeam(out_idx, next_out_idx, rim_spring, rim_damping, -1.0f, -1.0f, BEAM_NORMAL);
        addWBeam(in_idx, next_in_idx, rim_spring, rim_damping, -1.0f, -1.0f, BEAM_NORMAL);
        addWBeam(in_idx, next_out_idx, rim_spring, rim_damping, -1.0f, -1.0f, BEAM_NORMAL);

        if (rig_pos >= 0)
        {
            int target = rigidity_beam_side_1 ? out_idx : in_idx;
            addWBeam(rig_pos, target, tyre_spring, tyre_damping, -1.0f, -1.0f, BEAM_VIRTUAL);
        }
    }
}

void Actor::BuildDualRingWheelNodesAndBeams(
    int wheel_id,
    bool is_flexbody_wheel,
    unsigned int num_rays,
    node_t* axis_node_1,
    node_t* axis_node_2,
    node_t* arm_node,
    node_t* rigidity_node,
    float tyre_radius,
    float rim_radius,
    float wheel_mass,
    float tyre_spring,
    float tyre_damping,
    float rim_spring,
    float rim_damping,
    float tread_spring,
    float tread_damping,
    WheelPropulsion propulsion,
    WheelBraking braking,
    float node_friction,
    float node_volume,
    float node_surface,
    float deform_thresh,
    float break_thresh,
    float plastic_coef,
    bool rim_reverse,
    const std::string& rim_mesh,
    const std::string& band_material)
{
    num_rays = std::clamp(num_rays, 4u, 25u);
    if (tyre_radius <= 0.01f) tyre_radius = 0.45f;
    if (rim_radius <= 0.01f || rim_radius >= tyre_radius * 0.99f)
        rim_radius = tyre_radius * 0.6f;

    wheel_t& wheel = ar_wheels[wheel_id];
    Vector3 axis_vector = axis_node_2->RelPosition - axis_node_1->RelPosition;
    const float physAxisWidth = axis_vector.length();
    axis_vector.normalise();

    wheel.wh_braking = braking;
    wheel.wh_propulsed = propulsion;
    wheel.wh_num_nodes = static_cast<int>(2 * num_rays);
    wheel.wh_num_rim_nodes = static_cast<int>(2 * num_rays);
    wheel.wh_axis_node_0 = axis_node_1;
    wheel.wh_axis_node_1 = axis_node_2;
    wheel.wh_radius = tyre_radius;
    wheel.wh_rim_radius = rim_radius;
    // Match RoR ProcessWheel2: wh_width is assigned after axis normalization (1.0f for tyre_fric compat),
    // while wh_phys_width preserves the TRUE physical hub width in meters for hub-shear detection!
    wheel.wh_width = axis_vector.length();
    wheel.wh_phys_width = physAxisWidth;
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

    int a1_pos = axis_node_1->pos;
    int a2_pos = axis_node_2->pos;
    int rig_pos = rigidity_node ? rigidity_node->pos : -1;

    bool rigidity_beam_side_1 = false;
    if (rig_pos >= 0)
    {
        float d1 = ar_nodes_storage[rig_pos].RelPosition.distance(ar_nodes_storage[a1_pos].RelPosition);
        float d2 = ar_nodes_storage[rig_pos].RelPosition.distance(ar_nodes_storage[a2_pos].RelPosition);
        rigidity_beam_side_1 = (d1 < d2);
    }

    NodeNum_t base_node_index = static_cast<NodeNum_t>(ar_nodes_storage.size());
    wheel.wh_base_node_idx = base_node_index;

    auto pushWheelNode = [&](const Vector3& pos, float mass, float fric, bool isRim) -> NodeNum_t
    {
        NodeNum_t idx = static_cast<NodeNum_t>(ar_nodes_storage.size());
        ar_nodes_storage.emplace_back();
        node_t& n = ar_nodes_storage.back();
        n.pos = idx;
        n.RelPosition = pos;
        n.AbsPosition = ar_origin + pos;
        n.mass = mass;
        n.friction_coef = fric;
        n.volume_coef = node_volume;
        n.surface_coef = node_surface;
        n.buoyancy = ar_dry_mass / 15.0f;
        if (isRim)
        {
            n.nd_rim_node = true;
        }
        else
        {
            n.nd_contacter = true;
            n.nd_tyre_node = true;
        }
        ar_nodes_id.push_back(-1);
        ar_nodes_name.push_back("");
        ar_nodes_spawn_offsets.push_back(pos);
        ar_nodes_override_loadweights.push_back(-1.0f);
        ar_minimass.push_back(DEFAULT_MINIMASS);
        return idx;
    };

    if (is_flexbody_wheel)
    {
        // Exact upstream ActorSpawner::ProcessFlexBodyWheel (lines 4379-4578)
        Vector3 rim_ray_vector = axis_vector.perpendicular() * rim_radius;
        Quaternion ray_rotator(Degree(-360.0f / static_cast<float>(num_rays * 2)), axis_vector);
        const float node_mass = wheel_mass / (4.0f * static_cast<float>(num_rays));

        for (unsigned int i = 0; i < num_rays; ++i)
        {
            Vector3 p_out = ar_nodes_storage[a1_pos].RelPosition + rim_ray_vector;
            rim_ray_vector = ray_rotator * rim_ray_vector;
            NodeNum_t out_idx = pushWheelNode(p_out, node_mass, node_friction, true);

            Vector3 p_in = ar_nodes_storage[a2_pos].RelPosition + rim_ray_vector;
            rim_ray_vector = ray_rotator * rim_ray_vector;
            NodeNum_t in_idx = pushWheelNode(p_in, node_mass, node_friction, true);

            wheel.wh_rim_nodes[i * 2] = &ar_nodes_storage[out_idx];
            wheel.wh_rim_nodes[i * 2 + 1] = &ar_nodes_storage[in_idx];
        }

        Vector3 tyre_ray_vector = ray_rotator * (axis_vector.perpendicular() * tyre_radius);
        for (unsigned int i = 0; i < num_rays; ++i)
        {
            Vector3 p_out = ar_nodes_storage[a1_pos].RelPosition + tyre_ray_vector;
            tyre_ray_vector = ray_rotator * tyre_ray_vector;
            NodeNum_t out_idx = pushWheelNode(p_out, node_mass, node_friction, false);

            Vector3 p_in = ar_nodes_storage[a2_pos].RelPosition + tyre_ray_vector;
            tyre_ray_vector = ray_rotator * tyre_ray_vector;
            NodeNum_t in_idx = pushWheelNode(p_in, node_mass, node_friction, false);

            wheel.wh_nodes[i * 2] = &ar_nodes_storage[out_idx];
            wheel.wh_nodes[i * 2 + 1] = &ar_nodes_storage[in_idx];
        }
    }
    else
    {
        // Exact upstream ActorSpawner::ProcessWheel2 (lines 5089-5171)
        Vector3 rim_ray_vector(0.0f, rim_radius, 0.0f);
        Quaternion rim_ray_rotator(Degree(-360.0f / static_cast<float>(num_rays)), axis_vector);
        const float rim_node_mass = wheel_mass / (4.0f * static_cast<float>(num_rays));

        for (unsigned int i = 0; i < num_rays; ++i)
        {
            NodeNum_t out_idx = pushWheelNode(ar_nodes_storage[a1_pos].RelPosition + rim_ray_vector, rim_node_mass, node_friction, true);
            NodeNum_t in_idx = pushWheelNode(ar_nodes_storage[a2_pos].RelPosition + rim_ray_vector, rim_node_mass, node_friction, true);
            wheel.wh_rim_nodes[i * 2] = &ar_nodes_storage[out_idx];
            wheel.wh_rim_nodes[i * 2 + 1] = &ar_nodes_storage[in_idx];
            rim_ray_vector = rim_ray_rotator * rim_ray_vector;
        }

        Vector3 tyre_ray_vector = Quaternion(Degree(-180.0f / static_cast<float>(num_rays)), axis_vector) * Vector3(0.0f, tyre_radius, 0.0f);
        const float tyre_fric = wheel.wh_width * WHEEL_FRICTION_COEF;
        const float outer_mass = (0.67f * wheel_mass) / (2.0f * static_cast<float>(num_rays));
        const float inner_mass = (0.33f * wheel_mass) / (2.0f * static_cast<float>(num_rays));

        for (unsigned int i = 0; i < num_rays; ++i)
        {
            NodeNum_t out_idx = pushWheelNode(ar_nodes_storage[a1_pos].RelPosition + tyre_ray_vector, outer_mass, tyre_fric, false);
            NodeNum_t in_idx = pushWheelNode(ar_nodes_storage[a2_pos].RelPosition + tyre_ray_vector, inner_mass, tyre_fric, false);
            wheel.wh_nodes[i * 2] = &ar_nodes_storage[out_idx];
            wheel.wh_nodes[i * 2 + 1] = &ar_nodes_storage[in_idx];
            tyre_ray_vector = rim_ray_rotator * tyre_ray_vector;
        }
    }

    ar_num_nodes = static_cast<int>(ar_nodes_storage.size());
    ar_nodes = ar_nodes_storage.data();
    wheel.wh_axis_node_0 = &ar_nodes_storage[a1_pos];
    wheel.wh_axis_node_1 = &ar_nodes_storage[a2_pos];
    for (unsigned int i = 0; i < num_rays * 2; ++i)
    {
        wheel.wh_rim_nodes[i] = &ar_nodes_storage[base_node_index + static_cast<int>(i)];
        wheel.wh_nodes[i] = &ar_nodes_storage[base_node_index + static_cast<int>(num_rays * 2 + i)];
    }

    auto addWBeam = [&](int idx1, int idx2, float spring, float damp, float max_contraction, float max_extension, BeamType btype) -> int
    {
        int bi = static_cast<int>(ar_beams_storage.size());
        ar_beams_storage.emplace_back();
        beam_t& b = ar_beams_storage.back();
        b.p1 = &ar_nodes_storage[idx1];
        b.p2 = &ar_nodes_storage[idx2];
        b.bm_type = btype;
        b.k = spring;
        b.d = damp;
        b.strength = break_thresh;
        b.minmaxposnegstress = deform_thresh;
        b.maxposstress = deform_thresh;
        b.maxnegstress = -deform_thresh;
        b.plastic_coef = plastic_coef;
        if (max_contraction > 0.0f)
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
        ar_beams_diameter.push_back(DEFAULT_BEAM_DIAMETER);
        ar_beams_visual_cable.push_back(false);
        ar_num_beams = static_cast<int>(ar_beams_storage.size());
        ar_beams = ar_beams_storage.data();
        return bi;
    };

    if (is_flexbody_wheel)
    {
        for (unsigned int i = 0; i < num_rays; ++i)
        {
            int rim_out = base_node_index + static_cast<int>(i * 2);
            int rim_in = rim_out + 1;
            addWBeam(a1_pos, rim_out, rim_spring, rim_damping, -1.0f, -1.0f, BEAM_NORMAL);
            addWBeam(a2_pos, rim_in, rim_spring, rim_damping, -1.0f, -1.0f, BEAM_NORMAL);
            addWBeam(a2_pos, rim_out, rim_spring, rim_damping, -1.0f, -1.0f, BEAM_NORMAL);
            addWBeam(a1_pos, rim_in, rim_spring, rim_damping, -1.0f, -1.0f, BEAM_NORMAL);

            int rim_next_out = base_node_index + static_cast<int>(((i + 1) % num_rays) * 2);
            int rim_next_in = rim_next_out + 1;
            addWBeam(rim_out, rim_in, rim_spring, rim_damping, -1.0f, -1.0f, BEAM_NORMAL);
            addWBeam(rim_out, rim_next_out, rim_spring, rim_damping, -1.0f, -1.0f, BEAM_NORMAL);
            addWBeam(rim_in, rim_next_in, rim_spring, rim_damping, -1.0f, -1.0f, BEAM_NORMAL);
            addWBeam(rim_in, rim_next_out, rim_spring, rim_damping, -1.0f, -1.0f, BEAM_NORMAL);
        }

        for (unsigned int i = 0; i < num_rays; ++i)
        {
            int rim_idx = base_node_index + static_cast<int>(i * 2);
            int tyre_idx = base_node_index + static_cast<int>(i * 2 + num_rays * 2);
            int tyre_wrap = (i == 0) ? tyre_idx + static_cast<int>(num_rays * 2) : tyre_idx;

            addWBeam(rim_idx, tyre_idx, tyre_spring * 0.5f, tyre_damping, -1.0f, -1.0f, BEAM_NORMAL);
            addWBeam(rim_idx, tyre_wrap - 1, tyre_spring * 0.5f, tyre_damping, -1.0f, -1.0f, BEAM_NORMAL);
            addWBeam(rim_idx, tyre_wrap - 2, tyre_spring * 0.5f, tyre_damping, -1.0f, -1.0f, BEAM_NORMAL);

            addWBeam(rim_idx + 1, tyre_idx, tyre_spring * 0.5f, tyre_damping, -1.0f, -1.0f, BEAM_NORMAL);
            addWBeam(rim_idx + 1, tyre_idx + 1, tyre_spring * 0.5f, tyre_damping, -1.0f, -1.0f, BEAM_NORMAL);
            addWBeam(rim_idx + 1, tyre_wrap - 1, tyre_spring * 0.5f, tyre_damping, -1.0f, -1.0f, BEAM_NORMAL);

            int next_tyre_idx = base_node_index + static_cast<int>(((i + 1) % num_rays) * 2 + num_rays * 2);
            addWBeam(tyre_idx, tyre_idx + 1, tread_spring, tread_damping, -1.0f, -1.0f, BEAM_NORMAL);
            addWBeam(tyre_idx, next_tyre_idx, tread_spring, tread_damping, -1.0f, -1.0f, BEAM_NORMAL);
            addWBeam(tyre_idx + 1, next_tyre_idx + 1, tread_spring, tread_damping, -1.0f, -1.0f, BEAM_NORMAL);
            addWBeam(tyre_idx + 1, next_tyre_idx, tread_spring, tread_damping, -1.0f, -1.0f, BEAM_NORMAL);

            if (rig_pos >= 0)
            {
                int target = rigidity_beam_side_1 ? tyre_idx : (tyre_idx + 1);
                addWBeam(rig_pos, target, tyre_spring, tyre_damping, -1.0f, -1.0f, BEAM_VIRTUAL);
            }
        }

        const float support_sb = Math::Clamp(1.0f - ((rim_radius / tyre_radius) * 0.95f), 0.02f, 0.95f);
        for (unsigned int i = 0; i < num_rays; ++i)
        {
            int tyre_idx = base_node_index + static_cast<int>(i * 2 + num_rays * 2);
            addWBeam(a1_pos, tyre_idx, tyre_spring * 0.5f, tyre_damping, support_sb, 0.0f, BEAM_NORMAL);
            addWBeam(a2_pos, tyre_idx + 1, tyre_spring * 0.5f, tyre_damping, support_sb, 0.0f, BEAM_NORMAL);
        }
    }
    else
    {
        // Exact upstream ActorSpawner::ProcessWheel2 beams (lines 5188-5254)
        for (unsigned int i = 0; i < num_rays; ++i)
        {
            int rim_out = base_node_index + static_cast<int>(i * 2);
            int rim_in = rim_out + 1;
            int rim_next_out = base_node_index + static_cast<int>(((i + 1) % num_rays) * 2);
            int rim_next_in = rim_next_out + 1;

            // RoR's ProcessWheel2 sets shortbound on these beams but leaves
            // bounded == NOSHOCK.  Marking them SHOCK1 makes longbound == 0
            // act as a zero-extension limit and applies a spring as soon as
            // the rim spokes stretch, which pumps energy into the wheel.
            int rim_axis_outer_beam = addWBeam(a1_pos, rim_out, rim_spring, rim_damping, 0.66f, 0.0f, BEAM_NORMAL);
            ar_beams_storage[rim_axis_outer_beam].bounded = NOSHOCK;
            int rim_axis_inner_beam = addWBeam(a2_pos, rim_in, rim_spring, rim_damping, 0.66f, 0.0f, BEAM_NORMAL);
            ar_beams_storage[rim_axis_inner_beam].bounded = NOSHOCK;
            addWBeam(a2_pos, rim_out, rim_spring, rim_damping, -1.0f, -1.0f, BEAM_NORMAL);
            addWBeam(a1_pos, rim_in, rim_spring, rim_damping, -1.0f, -1.0f, BEAM_NORMAL);

            addWBeam(a1_pos, rim_out, rim_spring, rim_damping, -1.0f, -1.0f, BEAM_NORMAL);
            addWBeam(rim_out, rim_in, rim_spring, rim_damping, -1.0f, -1.0f, BEAM_NORMAL);
            addWBeam(rim_out, rim_next_out, rim_spring, rim_damping, -1.0f, -1.0f, BEAM_NORMAL);
            addWBeam(rim_in, rim_next_in, rim_spring, rim_damping, -1.0f, -1.0f, BEAM_NORMAL);
            addWBeam(rim_out, rim_next_in, rim_spring, rim_damping, -1.0f, -1.0f, BEAM_NORMAL);
            addWBeam(rim_in, rim_next_out, rim_spring, rim_damping, -1.0f, -1.0f, BEAM_NORMAL);

            if (rig_pos >= 0)
            {
                int target = rigidity_beam_side_1 ? rim_out : rim_in;
                addWBeam(rig_pos, target, rim_spring, rim_damping, -1.0f, -1.0f, BEAM_VIRTUAL);
            }

            int tyre_out = rim_out + static_cast<int>(2 * num_rays);
            int tyre_in = tyre_out + 1;
            int tyre_next_out = rim_next_out + static_cast<int>(2 * num_rays);
            int tyre_next_in = tyre_next_out + 1;

            // Tyre band
            addWBeam(tyre_out, tyre_next_out, tyre_spring, tyre_damping, -1.0f, -1.0f, BEAM_NORMAL);
            addWBeam(tyre_out, tyre_next_in, tyre_spring, tyre_damping, -1.0f, -1.0f, BEAM_NORMAL);
            addWBeam(tyre_in, tyre_next_out, tyre_spring, tyre_damping, -1.0f, -1.0f, BEAM_NORMAL);
            addWBeam(tyre_in, tyre_next_in, tyre_spring, tyre_damping, -1.0f, -1.0f, BEAM_NORMAL);
            // Tyre sidewalls
            addWBeam(tyre_out, rim_out, tyre_spring, tyre_damping, -1.0f, -1.0f, BEAM_NORMAL);
            addWBeam(tyre_out, rim_next_out, tyre_spring, tyre_damping, -1.0f, -1.0f, BEAM_NORMAL);
            addWBeam(tyre_in, rim_in, tyre_spring, tyre_damping, -1.0f, -1.0f, BEAM_NORMAL);
            addWBeam(tyre_in, rim_next_in, tyre_spring, tyre_damping, -1.0f, -1.0f, BEAM_NORMAL);
            // Reinforcement
            addWBeam(tyre_out, rim_in, tyre_spring, tyre_damping, -1.0f, -1.0f, BEAM_NORMAL);
            addWBeam(tyre_out, rim_next_in, tyre_spring, tyre_damping, -1.0f, -1.0f, BEAM_NORMAL);
            addWBeam(tyre_in, rim_out, tyre_spring, tyre_damping, -1.0f, -1.0f, BEAM_NORMAL);
            addWBeam(tyre_in, rim_next_out, tyre_spring, tyre_damping, -1.0f, -1.0f, BEAM_NORMAL);
            // Backpressure
            addWBeam(a1_pos, tyre_out, tyre_spring, tyre_damping, -1.0f, -1.0f, BEAM_NORMAL);
            addWBeam(a2_pos, tyre_in, tyre_spring, tyre_damping, -1.0f, -1.0f, BEAM_NORMAL);
        }
    }
}

void Actor::RecalculateNodeMasses()
{
    m_step_limits_dirty = true;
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
        if (!ar_nodes[i].nd_tyre_node && !ar_nodes[i].nd_cinecam_node &&
            !(ar_minimass_skip_loaded_nodes && ar_nodes[i].nd_loaded_mass) &&
            ar_nodes[i].mass < ar_minimass[i])
        {
            ar_nodes[i].mass = ar_minimass[i];
        }
    }

    ar_total_mass = 0.0f;
    for (int i = 0; i < ar_num_nodes; i++)
    {
        ar_total_mass += ar_nodes[i].mass;
        ar_nodes[i].inv_mass = 1.0f / std::max(1e-4f, ar_nodes[i].mass);
    }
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

void Actor::BuildRigidChassisPartition()
{
    m_rigid_partition_built = true;
    m_rigid_active = false;
    m_rigid_dirty = true;
    m_node_is_rigid.assign(ar_num_nodes, 0);
    m_rigid_nodes.clear();
    m_free_nodes.clear();
    m_rigid_local_offsets.clear();
    m_rigid_active_beams.clear();

    if (ar_num_nodes < 6 || !ar_nodes)
        return;

    std::vector<uint8_t> isDynamic(ar_num_nodes, 0);
    for (int i = 0; i < ar_num_nodes; ++i)
    {
        if (ar_nodes[i].nd_tyre_node || ar_nodes[i].nd_immovable)
            isDynamic[i] = 1;
    }
    for (int i = 0; i < ar_num_wheels; ++i)
    {
        const auto& wh = ar_wheels[i];
        auto markWheelHubAndNeighbors = [&](const node_t* hub) {
            if (!hub) return;
            const int hpos = hub->pos;
            isDynamic[hpos] = 1;
            // Keep steering knuckles, kingpins, solid axle ends, and suspension spindles free
            // (1-hop non-tyre neighbors of every wheel axis node).
            for (int bid : ar_node_to_beam_connections[hpos])
            {
                const auto& b = ar_beams[bid];
                if (b.bm_broken || b.bm_disabled) continue;
                const int other = (b.p1->pos == hpos) ? b.p2->pos : b.p1->pos;
                if (!ar_nodes[other].nd_tyre_node)
                    isDynamic[other] = 1;
            }
        };
        markWheelHubAndNeighbors(wh.wh_axis_node_0);
        markWheelHubAndNeighbors(wh.wh_axis_node_1);
        if (wh.wh_arm_node) isDynamic[wh.wh_arm_node->pos] = 1;
    }
    for (int i = 0; i < ar_num_beams; ++i)
    {
        const auto& b = ar_beams[i];
        if (b.p1->nd_tyre_node || b.p2->nd_tyre_node) continue;
        if (b.bm_type == BEAM_HYDRO ||
            b.bounded == SHOCK1 || b.bounded == SHOCK2 || b.bounded == SHOCK3 ||
            b.bounded == ROPE)
        {
            isDynamic[b.p1->pos] = 1;
            isDynamic[b.p2->pos] = 1;
        }
    }
    for (int ci = 0; ci <= MAX_COMMANDS; ++ci)
    {
        for (const auto& cb : ar_command_key[ci].beams)
        {
            const int bi = static_cast<int>(cb.cmb_beam_index);
            if (bi >= 0 && bi < ar_num_beams)
            {
                const auto& b = ar_beams[bi];
                isDynamic[b.p1->pos] = 1;
                isDynamic[b.p2->pos] = 1;
            }
        }
    }
    for (const auto& sn : ar_slidenodes)
    {
        if (sn.slideNode >= 0 && sn.slideNode < ar_num_nodes) isDynamic[sn.slideNode] = 1;
        for (NodeNum_t rn : sn.railNodes)
            if (rn >= 0 && rn < ar_num_nodes) isDynamic[rn] = 1;
    }
    for (int i = 0; i < ar_num_rotators; ++i)
    {
        const auto& r = ar_rotators[i];
        for (int k = 0; k < 4; ++k)
        {
            if (r.nodes1[k] >= 0 && r.nodes1[k] < ar_num_nodes) isDynamic[r.nodes1[k]] = 1;
            if (r.nodes2[k] >= 0 && r.nodes2[k] < ar_num_nodes) isDynamic[r.nodes2[k]] = 1;
        }
    }

    // Find the largest connected component of non-dynamic structural nodes via BFS.
    std::vector<int> comp(ar_num_nodes, -1);
    std::vector<int> bfs;
    bfs.reserve(ar_num_nodes);
    int bestComp = -1;
    int bestSize = 0;
    int cid = 0;
    for (int i = 0; i < ar_num_nodes; ++i)
    {
        if (isDynamic[i] || comp[i] != -1) continue;
        bfs.clear();
        bfs.push_back(i);
        comp[i] = cid;
        size_t head = 0;
        while (head < bfs.size())
        {
            const int u = bfs[head++];
            for (int bid : ar_node_to_beam_connections[u])
            {
                const auto& b = ar_beams[bid];
                if (b.bm_broken || b.bm_disabled) continue;
                const int v = (b.p1->pos == u) ? b.p2->pos : b.p1->pos;
                if (!isDynamic[v] && comp[v] == -1)
                {
                    comp[v] = cid;
                    bfs.push_back(v);
                }
            }
        }
        if (static_cast<int>(bfs.size()) > bestSize)
        {
            bestSize = static_cast<int>(bfs.size());
            bestComp = cid;
        }
        ++cid;
    }

    if (bestComp < 0 || bestSize < 6)
        return;

    m_rigid_nodes.reserve(bestSize);
    m_free_nodes.reserve(ar_num_nodes - bestSize);
    for (int i = 0; i < ar_num_nodes; ++i)
    {
        if (comp[i] == bestComp)
        {
            m_node_is_rigid[i] = 1;
            m_rigid_nodes.push_back(i);
        }
        else
        {
            m_free_nodes.push_back(i);
        }
    }

    m_rigid_active_beams.reserve(ar_num_beams);
    for (int i = 0; i < ar_num_beams; ++i)
    {
        const auto& b = ar_beams[i];
        if (!(m_node_is_rigid[b.p1->pos] && m_node_is_rigid[b.p2->pos]))
            m_rigid_active_beams.push_back(i);
    }

    CaptureRigidChassisState();
}

void Actor::CaptureRigidChassisState()
{
    m_rigid_dirty = false;
    m_rigid_active = false;
    if (m_rigid_nodes.size() < 6 || !ar_nodes)
        return;

    double totalMass = 0.0;
    double cx = 0.0, cy = 0.0, cz = 0.0;
    double vx = 0.0, vy = 0.0, vz = 0.0;
    for (int nid : m_rigid_nodes)
    {
        const node_t& n = ar_nodes[nid];
        const double m = std::max(0.1, static_cast<double>(n.mass));
        totalMass += m;
        cx += m * n.RelPosition.x;
        cy += m * n.RelPosition.y;
        cz += m * n.RelPosition.z;
        vx += m * n.Velocity.x;
        vy += m * n.Velocity.y;
        vz += m * n.Velocity.z;
    }
    if (totalMass < 10.0)
        return;

    m_rigid_mass = static_cast<float>(totalMass);
    m_rigid_inv_mass = static_cast<float>(1.0 / totalMass);
    m_rigid_cm = Vector3(static_cast<float>(cx / totalMass), static_cast<float>(cy / totalMass), static_cast<float>(cz / totalMass));
    m_rigid_vel = Vector3(static_cast<float>(vx / totalMass), static_cast<float>(vy / totalMass), static_cast<float>(vz / totalMass));
    m_rigid_rot = Quaternion::IDENTITY;

    m_rigid_local_offsets.resize(m_rigid_nodes.size());
    double ixx = 0.0, iyy = 0.0, izz = 0.0, ixy = 0.0, ixz = 0.0, iyz = 0.0;
    Vector3 angMom = Vector3::ZERO;
    for (size_t k = 0; k < m_rigid_nodes.size(); ++k)
    {
        const node_t& n = ar_nodes[m_rigid_nodes[k]];
        const Vector3 r = n.RelPosition - m_rigid_cm;
        m_rigid_local_offsets[k] = r;
        const double m = std::max(0.1, static_cast<double>(n.mass));
        const double rx = r.x, ry = r.y, rz = r.z;
        ixx += m * (ry * ry + rz * rz);
        iyy += m * (rx * rx + rz * rz);
        izz += m * (rx * rx + ry * ry);
        ixy -= m * rx * ry;
        ixz -= m * rx * rz;
        iyz -= m * ry * rz;
        angMom += r.crossProduct(n.Velocity - m_rigid_vel) * static_cast<float>(m);
    }

    // Small diagonal regularization ensures a well-conditioned inverse even on thin frames.
    const double reg = std::max(0.05, totalMass * 1e-4);
    m_rigid_inertia = Matrix3(
        static_cast<float>(ixx + reg), static_cast<float>(ixy), static_cast<float>(ixz),
        static_cast<float>(ixy), static_cast<float>(iyy + reg), static_cast<float>(iyz),
        static_cast<float>(ixz), static_cast<float>(iyz), static_cast<float>(izz + reg));

    const float det =
        m_rigid_inertia.m[0][0] * (m_rigid_inertia.m[1][1] * m_rigid_inertia.m[2][2] - m_rigid_inertia.m[1][2] * m_rigid_inertia.m[2][1]) -
        m_rigid_inertia.m[0][1] * (m_rigid_inertia.m[1][0] * m_rigid_inertia.m[2][2] - m_rigid_inertia.m[1][2] * m_rigid_inertia.m[2][0]) +
        m_rigid_inertia.m[0][2] * (m_rigid_inertia.m[1][0] * m_rigid_inertia.m[2][1] - m_rigid_inertia.m[1][1] * m_rigid_inertia.m[2][0]);
    if (det <= 1e-2f)
        return;

    m_rigid_inv_inertia = m_rigid_inertia.Inverse();
    m_rigid_angvel = m_rigid_inv_inertia * angMom;
    m_rigid_active = true;
}

void Actor::SetPhysicsStep(float dt, bool simplified, bool rigidChassis)
{
    ar_simplified_physics = simplified;
    const bool liteChanged = (ar_rigid_chassis != rigidChassis);
    ar_rigid_chassis = rigidChassis;
    if (rigidChassis)
    {
        m_rigid_active = false;
        if (!m_lite.built)
            BuildLitePhysics();
        if (liteChanged || m_lite.dirty)
            CaptureLitePhysics();
    }
    else if (liteChanged)
    {
        m_lite.active = false;
        m_lite.dirty = true;
        m_rigid_active = false;
        m_rigid_dirty = true;
    }

    if (m_step_dt == dt && !liteChanged && !m_step_limits_dirty) return;
    m_step_dt = dt;
    m_step_limits_dirty = false;
    m_beam_step_scale.clear();
    m_beam_step_cap.clear();
    if (rigidChassis) return;
    const bool fullRate = (dt == PHYSICS_DT);

    // Bound the highest spring/damper frequencies at each node for semi-implicit Euler.
    // Coarse (LITE) step: retain the original 2000 Hz stability margin for rigs already above the conservative
    // bound, and prioritize wheels, steering hydros, and suspension links before softening body panels.
    // Full 2000 Hz step: upstream RoR integrates every beam explicitly as `-k*diff - d*v`. The limiter only
    // touches nodes whose summed load dt*(dt*k + 2*d) exceeds 4*m (single-DOF explicit stability edge), e.g.
    // sub-kilogram meshwheels2 tyre nodes with stiff rims (Kurogane K-250 free-floating energy 7 J -> 27 kJ without
    // it). Regular chassis nodes stay bit-exact upstream; upstream-stable mods (e.g. 1988 Accord) keep the same
    // energy behaviour as pure upstream integration.
    const double nodeBudget = fullRate ? 4.0 : 1.8;
    m_beam_step_scale.assign(ar_num_beams, Vector2(1.f, 1.f));
    m_beam_step_cap.assign(ar_num_beams, 0.f);
    auto isDynamicShock = [](const beam_t& beam) {
        return beam.bounded == SHOCK1 || beam.bounded == SHOCK2 || beam.bounded == SHOCK3;
    };
    std::vector<uint8_t> isWheelHubNode(ar_num_nodes, 0);
    for (int w = 0; w < ar_num_wheels; ++w)
    {
        const auto& wh = ar_wheels[w];
        if (wh.wh_axis_node_0) isWheelHubNode[wh.wh_axis_node_0->pos] = 1;
        if (wh.wh_axis_node_1) isWheelHubNode[wh.wh_axis_node_1->pos] = 1;
        if (wh.wh_arm_node) isWheelHubNode[wh.wh_arm_node->pos] = 1;
    }
    std::vector<uint8_t> isPriorityBeam(ar_num_beams, 0);
    for (int i = 0; i < ar_num_beams; ++i)
    {
        const auto& beam = ar_beams[i];
        if (beam.bm_type == BEAM_HYDRO ||
            beam.p1->nd_tyre_node || beam.p2->nd_tyre_node ||
            isWheelHubNode[beam.p1->pos] || isWheelHubNode[beam.p2->pos])
        {
            isPriorityBeam[i] = 1;
        }
        if (!isDynamicShock(beam)) continue;
        const float m1 = beam.p1->mass, m2 = beam.p2->mass;
        const float mu = (m1 + m2 > 0.f) ? (m1 * m2 / (m1 + m2)) : 0.f;
        m_beam_step_cap[i] = std::max(1e-4f, static_cast<float>(nodeBudget) * mu);
    }

    auto computeWaterFillCap = [](std::vector<double>& vals, double budget) -> double {
        if (vals.empty()) return budget;
        std::sort(vals.begin(), vals.end());
        double rem = std::max(0.0, budget);
        double cap = 0.0;
        for (size_t i = 0; i < vals.size(); ++i)
        {
            cap = rem / static_cast<double>(vals.size() - i);
            if (vals[i] >= cap) break;
            rem -= vals[i];
        }
        return std::max(1e-4, cap);
    };

    auto applyBeamCap = [&](int id, double cap) {
        const auto& beam = ar_beams[id];
        if (isDynamicShock(beam))
        {
            m_beam_step_cap[id] = std::min(m_beam_step_cap[id], static_cast<float>(std::max(1e-4, cap)));
            return;
        }
        const double elastic = dt * dt * std::abs(beam.k);
        const double damping = 2.0 * dt * std::abs(beam.d);
        if (elastic + damping <= cap) return;
        const double elasticBudget = cap - std::min(0.25 * cap, damping);
        const double ks = elastic > elasticBudget ? elasticBudget / elastic : 1.0;
        auto& scale = m_beam_step_scale[id];
        scale.x = std::min(scale.x, static_cast<float>(ks));
        if (damping > 0.0)
            scale.y = std::min(scale.y, static_cast<float>((cap - ks * elastic) / damping));
    };

    std::vector<double> demands;
    std::vector<double> prioDemands;
    std::vector<double> bodyDemands;
    for (int n = 0; n < ar_num_nodes; ++n)
    {
        const auto& links = ar_node_to_beam_connections[n];
        if (links.empty()) continue;
        // Rigid chassis nodes move as part of the massive 6-DOF core; internal rigid-rigid
        // beams are skipped so interface suspension/steering beams keep full crisp stiffness.
        const bool nodeIsRigid = (ar_rigid_chassis && m_rigid_active &&
                                  n < static_cast<int>(m_node_is_rigid.size()) && m_node_is_rigid[n] != 0);
        demands.clear();
        prioDemands.clear();
        bodyDemands.clear();
        double total = 0.0, reference = 0.0;
        for (int id : links)
        {
            const auto& beam = ar_beams[id];
            if (nodeIsRigid)
            {
                const int other = (beam.p1->pos == n) ? beam.p2->pos : beam.p1->pos;
                if (other < static_cast<int>(m_node_is_rigid.size()) && m_node_is_rigid[other] != 0)
                    continue;
            }
            const double k = std::abs(beam.k), d = std::abs(beam.d);
            const double cost = dt * (dt * k + 2.0 * d);
            total += cost;
            reference += PHYSICS_DT * (PHYSICS_DT * k + 2.0 * d);
            demands.push_back(cost);
            if (isPriorityBeam[id])
                prioDemands.push_back(cost);
            else
                bodyDemands.push_back(cost);
        }
        if (demands.empty()) continue;
        const double effMass = nodeIsRigid ? std::max<double>(ar_nodes[n].mass, 0.25 * m_rigid_mass) : static_cast<double>(ar_nodes[n].mass);
        double available = fullRate ? (nodeBudget * effMass) : std::max(nodeBudget * effMass, reference);
        if (total <= available)
        {
            for (int id : links)
            {
                const auto& beam = ar_beams[id];
                if (!isDynamicShock(beam)) continue;
                const double cost = dt * (dt * std::abs(beam.k) + 2.0 * std::abs(beam.d));
                const double room = std::max(1e-4, available - (total - cost));
                m_beam_step_cap[id] = std::min(m_beam_step_cap[id], static_cast<float>(room));
            }
            continue;
        }
        if (!prioDemands.empty() && !bodyDemands.empty())
        {
            // Give steering/wheel/hub links a gentle priority (+25% over uniform share)
            // without starving adjacent structural/support beams that carry suspension load.
            const double uniformCap = computeWaterFillCap(demands, available);
            const double prioCap = uniformCap * 1.25;
            double prioUsed = 0.0;
            for (double c : prioDemands) prioUsed += std::min(c, prioCap);
            const double bodyBudget = std::max(0.50 * available, available - prioUsed);
            const double bodyCap = computeWaterFillCap(bodyDemands, bodyBudget);
            for (int id : links)
                applyBeamCap(id, isPriorityBeam[id] ? prioCap : bodyCap);
        }
        else
        {
            const double cap = computeWaterFillCap(demands, available);
            for (int id : links)
                applyBeamCap(id, cap);
        }
    }

    if (fullRate)
    {
        // Keep the exact upstream fast path when no static beam needed limiting and no node is anywhere near its
        // budget (dynamic shock caps then could never engage either).
        bool anyScaled = false;
        for (const auto& sc : m_beam_step_scale)
            if (sc.x < 1.f || sc.y < 1.f) { anyScaled = true; break; }
        bool anyTightShock = false;
        for (int i = 0; i < ar_num_beams && !anyTightShock; ++i)
        {
            if (!isDynamicShock(ar_beams[i])) continue;
            const float m1 = ar_beams[i].p1->mass, m2 = ar_beams[i].p2->mass;
            const float mu = (m1 + m2 > 0.f) ? (m1 * m2 / (m1 + m2)) : 0.f;
            if (m_beam_step_cap[i] < static_cast<float>(nodeBudget) * mu * 0.999f) anyTightShock = true;
        }
        if (!anyScaled && !anyTightShock)
        {
            m_beam_step_scale.clear();
            m_beam_step_cap.clear();
        }
    }
}

void Actor::StepPhysics(Collisions* collisions, float gravity, bool doUpdate, int num_steps, bool hasWater, float waterLine, float waterTime)
{
    if (ar_physics_paused || ar_ongoing_reset)
        return;

    if (ar_state == ActorState::NETWORKED_OK)
    {
        // Advance remote car nodes continuously at 2000 Hz along interpolated velocity so fast
        // remote vehicles never tunnel through thin 4 cm triangle shells between render frames!
        if (ar_num_nodes > 0 && ar_nodes)
        {
            const float dt = m_step_dt;
            Vector3 bmin(1e30f, 1e30f, 1e30f), bmax(-1e30f, -1e30f, -1e30f);
            for (int i = 0; i < ar_num_nodes; ++i)
            {
                node_t& nd = ar_nodes[i];
                nd.AbsPosition += nd.Velocity * dt;
                nd.RelPosition = nd.AbsPosition - ar_origin;
                const Vector3& p = nd.AbsPosition;
                if (p.x < bmin.x) bmin.x = p.x;
                if (p.x > bmax.x) bmax.x = p.x;
                if (p.y < bmin.y) bmin.y = p.y;
                if (p.y > bmax.y) bmax.y = p.y;
                if (p.z < bmin.z) bmin.z = p.z;
                if (p.z > bmax.z) bmax.z = p.z;
            }
            ar_bounding_box = AxisAlignedBox(bmin - BOUNDING_BOX_PADDING, bmax + BOUNDING_BOX_PADDING);
        }
        return;
    }

    if (ar_state != ActorState::LOCAL_SIMULATED)
        return;

    if (ar_rigid_chassis)
    {
        if (!m_lite.built)
            BuildLitePhysics();
        if (m_lite.dirty || !m_lite.active)
            CaptureLitePhysics();
        if (m_lite.active)
        {
            StepLitePhysics(collisions, gravity, doUpdate, num_steps, hasWater, waterLine, waterTime);
            return;
        }
    }

    // CalcNodes fuses UpdateBoundingBoxes() in the same L1-hot pass over ar_nodes!
    this->CalcNodes(collisions, gravity, hasWater, waterLine, waterTime);
    this->CalcFuseDrag();
    this->CalcDifferentials();
    this->CalcWheels(doUpdate, num_steps);
    this->CalcShocks(doUpdate, num_steps);
    this->CalcHydros();
    this->CalcCommands(doUpdate);
    this->CalcTruckEngine(doUpdate);
    this->CalcSlideNodes();
    if (ar_rigid_chassis)
    {
        if (m_beam_step_scale.empty()) CalcBeams<false, true>(doUpdate);
        else CalcBeams<true, true>(doUpdate);
    }
    else
    {
        if (m_beam_step_scale.empty()) CalcBeams<false, false>(doUpdate);
        else CalcBeams<true, false>(doUpdate);
    }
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
        const float frameDt = m_step_dt * static_cast<float>(std::max(1, num_steps));
        UpdateEngineAndRadiatorDamage(frameDt);
        UpdateSurfaceScratches(frameDt);
        UpdateTyrePressureAndPunctures(frameDt);

        if (ar_blinker_mode != 0)
        {
            ar_blinker_timer += m_step_dt * static_cast<float>(std::max(1, num_steps));
            ar_blinker_phase = (std::fmod(ar_blinker_timer, 0.76f) < 0.38f);
        }
        else
        {
            ar_blinker_timer = 0.0f;
            ar_blinker_phase = false;
        }
        if (ar_beacons_on)
            ar_beacon_timer += m_step_dt * static_cast<float>(std::max(1, num_steps));
        else
            ar_beacon_timer = 0.0f;
    }
}

void Actor::CalcNodes(Collisions* collisions, float gravity, bool hasWater, float waterLine, float waterTime)
{
    node_t* __restrict nodes = ar_nodes;
    const int numNodes = ar_num_nodes;
    const bool hasFusedrag = m_has_fusedrag;
    const bool aeroDrag = !hasFusedrag && !ar_disable_aerodyn_turbulent_drag;
    const Vector3 fusedrag = ar_fusedrag;
    const Vector3 origin = ar_origin;
    const NodeNum_t camNode = ar_main_camera_node_pos;
    constexpr float MAX_SPEED_SQ = 6860.0f * 6860.0f;
    int underwaterNodes = 0;

    float minX = 1e30f, minY = 1e30f, minZ = 1e30f;
    float maxX = -1e30f, maxY = -1e30f, maxZ = -1e30f;

    const Vector3 safeMin = m_static_safe_box.getMinimum();
    const Vector3 safeMax = m_static_safe_box.getMaximum();
    bool hasSafeBox = !m_static_safe_box.isNull();
    bool skipStatic = m_skip_static_collisions && hasSafeBox;
    float staticMaxY = hasSafeBox ? m_static_max_y : 1e30f;

    if (ar_rigid_chassis && m_rigid_active)
    {
        if (m_rigid_dirty)
            CaptureRigidChassisState();
        if (m_rigid_active)
        {
            // 1. Integrate free dynamic nodes (wheels, tires, suspension hubs, steering, actuators)
            for (int nid : m_free_nodes)
            {
                node_t& n = nodes[nid];
                if (!n.nd_no_ground_contact && collisions)
                {
                    const Vector3 oripos = n.AbsPosition;
                    const bool gContact = collisions->groundCollisionFast(&n, m_step_dt);
                    bool mContact = false;
                    if (hasSafeBox && __builtin_expect(
                            oripos.x < safeMin.x || oripos.x > safeMax.x ||
                            oripos.y < safeMin.y || oripos.y > safeMax.y ||
                            oripos.z < safeMin.z || oripos.z > safeMax.z, 0))
                    {
                        hasSafeBox = false;
                        skipStatic = false;
                        m_skip_static_collisions = false;
                        staticMaxY = 1e30f;
                        m_static_max_y = 1e30f;
                    }
                    if (!skipStatic && oripos.y <= staticMaxY)
                        mContact = collisions->nodeCollision(&n, m_step_dt);
                    n.nd_has_ground_contact = (gContact || mContact);
                    if (__builtin_expect(gContact || mContact, 0) && !n.nd_tyre_node && !n.nd_rim_node && !n.nd_cinecam_node)
                    {
                        const float vSqC = n.Velocity.squaredLength();
                        const bool wasDmg = n.nd_damaged;
                        if (mContact && vSqC > 48.0f)
                            n.nd_damaged = true;
                        if (vSqC > 0.14f)
                        {
                            const float spd = approx_sqrt(vSqC);
                            // Gentle wall brush (>= 1.4 km/h) reliably leaves light clearcoat marks right at contact;
                            // heavy grind builds deep gouges & peeled paint!
                            float scrAdd = Math::Clamp((spd - 0.30f) * (mContact ? 7.2f : 2.6f) * m_step_dt, 0.0f, 0.10f);
                            if (mContact && n.nd_scrape < 0.12f)
                                scrAdd = std::max(scrAdd, 0.045f);
                            if (scrAdd > 1e-5f)
                            {
                                n.nd_scrape = std::min(1.0f, n.nd_scrape + scrAdd);
                                const float stampRad = Math::Clamp(0.22f + (spd - 1.0f) * 0.015f, 0.22f, 0.38f);
                                RecordLocalScrape(static_cast<NodeNum_t>(nid), n.AbsPosition, n.Velocity, scrAdd * 1.45f, stampRad);
                            }
                            if ((vSqC > 24.0f || (mContact && vSqC > 7.5f) || (!wasDmg && n.nd_damaged)) && ar_spark_events.size() < 20)
                            {
                                const uint8_t kind = (!wasDmg && n.nd_damaged) ? 2u : ((vSqC > 24.0f) ? 0u : 1u);
                                ar_spark_events.push_back({n.AbsPosition, n.Velocity, Math::Clamp((spd - 2.4f) * 0.10f, 0.20f, 1.0f), kind});
                            }
                        }
                    }
                    if (n.nd_has_ground_contact || n.nd_has_mesh_contact)
                        n.RelPosition += n.AbsPosition - oripos;
                }

                const float invMass = n.inv_mass;
                if (__builtin_expect(nid == camNode, 0))
                    m_camera_gforces_accu += n.Forces * invMass;

                if (__builtin_expect(!n.nd_immovable, 1))
                {
                    n.Velocity += n.Forces * (invMass * m_step_dt);
                    n.RelPosition += n.Velocity * m_step_dt;
                    n.AbsPosition = origin + n.RelPosition;
                }

                const Vector3& ap = n.AbsPosition;
                if (ap.x < minX) minX = ap.x;
                if (ap.x > maxX) maxX = ap.x;
                if (ap.y < minY) minY = ap.y;
                if (ap.y > maxY) maxY = ap.y;
                if (ap.z < minZ) minZ = ap.z;
                if (ap.z > maxZ) maxZ = ap.z;

                n.Forces = Vector3(0.0f, n.mass * gravity, 0.0f);
                const float vSq = n.Velocity.squaredLength();
                if (__builtin_expect(vSq > MAX_SPEED_SQ && !ar_ongoing_reset, 0))
                {
                    SoftReset();
                    return;
                }
                const Real approx_speed = approx_sqrt(vSq);
                if (hasFusedrag)
                    n.Forces += fusedrag;
                else if (aeroDrag)
                    n.Forces -= (DEFAULT_DRAG * approx_speed) * n.Velocity;

                // Detached wheels from an exploded vehicle experience natural rolling/tumble drag on ground
                // so blown-off tyres come to a realistic stop instead of endlessly rolling & crashing into cars!
                if (__builtin_expect(ar_exploded && n.nd_tyre_node && n.nd_has_ground_contact, 0))
                    n.Forces -= n.Velocity * (n.mass * 3.8f);

                if (hasWater)
                {
                    const float waveY = waterLine + 0.05f * std::sin(ap.x * 0.16f + waterTime * 1.4f) * std::cos(ap.z * 0.14f + waterTime * 1.1f);
                    if (ap.y < waveY)
                    {
                        n.nd_under_water = true;
                        underwaterNodes++;
                        const float subm = Math::Clamp((waveY - ap.y) * 4.0f, 0.0f, 1.0f);
                        n.Forces -= ((DEFAULT_WATERDRAG * approx_speed + 12.0f) * subm) * n.Velocity;
                        float buoyForce = n.buoyancy + (n.nd_tyre_node ? n.mass * 4.5f : 0.0f);
                        n.Forces.y += buoyForce * subm;
                    }
                    else
                    {
                        n.nd_under_water = false;
                    }
                }
                else
                {
                    n.nd_under_water = false;
                }
            }

            // 2. Accumulate forces & torques on the 6-DOF rigid chassis core
            Vector3 fBody(0.0f, m_rigid_mass * gravity, 0.0f);
            Vector3 tauBody = Vector3::ZERO;
            const size_t nRigid = m_rigid_nodes.size();
            for (size_t k = 0; k < nRigid; ++k)
            {
                const int nid = m_rigid_nodes[k];
                node_t& n = nodes[nid];
                if (!n.nd_no_ground_contact && collisions)
                {
                    const Vector3 oripos = n.AbsPosition;
                    const bool gContact = collisions->groundCollisionFast(&n, m_step_dt);
                    bool mContact = false;
                    if (hasSafeBox && __builtin_expect(
                            oripos.x < safeMin.x || oripos.x > safeMax.x ||
                            oripos.y < safeMin.y || oripos.y > safeMax.y ||
                            oripos.z < safeMin.z || oripos.z > safeMax.z, 0))
                    {
                        hasSafeBox = false;
                        skipStatic = false;
                        m_skip_static_collisions = false;
                        staticMaxY = 1e30f;
                        m_static_max_y = 1e30f;
                    }
                    if (!skipStatic && oripos.y <= staticMaxY)
                        mContact = collisions->nodeCollision(&n, m_step_dt);
                    n.nd_has_ground_contact = (gContact || mContact);
                    if (__builtin_expect(gContact || mContact, 0) && !n.nd_tyre_node && !n.nd_rim_node && !n.nd_cinecam_node)
                    {
                        const float vSqC = n.Velocity.squaredLength();
                        const bool wasDmg = n.nd_damaged;
                        if (mContact && vSqC > 48.0f)
                            n.nd_damaged = true;
                        if (vSqC > 0.14f)
                        {
                            const float spd = approx_sqrt(vSqC);
                            // Gentle wall brush (>= 1.4 km/h) reliably leaves light clearcoat marks right at contact;
                            // heavy grind builds deep gouges & peeled paint!
                            float scrAdd = Math::Clamp((spd - 0.30f) * (mContact ? 7.2f : 2.6f) * m_step_dt, 0.0f, 0.10f);
                            if (mContact && n.nd_scrape < 0.12f)
                                scrAdd = std::max(scrAdd, 0.045f);
                            if (scrAdd > 1e-5f)
                            {
                                n.nd_scrape = std::min(1.0f, n.nd_scrape + scrAdd);
                                const float stampRad = Math::Clamp(0.22f + (spd - 1.0f) * 0.015f, 0.22f, 0.38f);
                                RecordLocalScrape(static_cast<NodeNum_t>(nid), n.AbsPosition, n.Velocity, scrAdd * 1.45f, stampRad);
                            }
                            if ((vSqC > 24.0f || (mContact && vSqC > 7.5f) || (!wasDmg && n.nd_damaged)) && ar_spark_events.size() < 20)
                            {
                                const uint8_t kind = (!wasDmg && n.nd_damaged) ? 2u : ((vSqC > 24.0f) ? 0u : 1u);
                                ar_spark_events.push_back({n.AbsPosition, n.Velocity, Math::Clamp((spd - 2.4f) * 0.10f, 0.20f, 1.0f), kind});
                            }
                        }
                    }
                }
                if (hasWater)
                {
                    const Vector3& ap = n.AbsPosition;
                    const float waveY = waterLine + 0.05f * std::sin(ap.x * 0.16f + waterTime * 1.4f) * std::cos(ap.z * 0.14f + waterTime * 1.1f);
                    if (ap.y < waveY)
                    {
                        n.nd_under_water = true;
                        underwaterNodes++;
                        const float subm = Math::Clamp((waveY - ap.y) * 4.0f, 0.0f, 1.0f);
                        const float spd = approx_sqrt(n.Velocity.squaredLength());
                        n.Forces -= ((DEFAULT_WATERDRAG * spd + 12.0f) * subm) * n.Velocity;
                        n.Forces.y += n.buoyancy * subm;
                    }
                    else
                    {
                        n.nd_under_water = false;
                    }
                }
                else
                {
                    n.nd_under_water = false;
                }

                if (n.Forces.squaredLength() > 0.0f)
                {
                    fBody += n.Forces;
                    tauBody += (n.RelPosition - m_rigid_cm).crossProduct(n.Forces);
                    n.Forces = Vector3::ZERO;
                }
            }

            // Aerodynamic drag once for the whole rigid chassis
            const float bodyVelSq = m_rigid_vel.squaredLength();
            if (__builtin_expect(bodyVelSq > MAX_SPEED_SQ && !ar_ongoing_reset, 0))
            {
                SoftReset();
                return;
            }
            if (hasFusedrag)
                fBody += fusedrag * static_cast<float>(nRigid);
            else if (aeroDrag)
                fBody -= (DEFAULT_DRAG * approx_sqrt(bodyVelSq) * static_cast<float>(nRigid)) * m_rigid_vel;

            if (camNode >= 0 && camNode < ar_num_nodes && m_node_is_rigid[camNode])
                m_camera_gforces_accu += fBody * m_rigid_inv_mass;

            auto quatToMat = [](const Quaternion& q) -> Matrix3 {
                const float xx = q.x * q.x, yy = q.y * q.y, zz = q.z * q.z;
                const float xy = q.x * q.y, xz = q.x * q.z, yz = q.y * q.z;
                const float wx = q.w * q.x, wy = q.w * q.y, wz = q.w * q.z;
                return Matrix3(
                    1.f - 2.f * (yy + zz), 2.f * (xy - wz),       2.f * (xz + wy),
                    2.f * (xy + wz),       1.f - 2.f * (xx + zz), 2.f * (yz - wx),
                    2.f * (xz - wy),       2.f * (yz + wx),       1.f - 2.f * (xx + yy));
            };

            const Matrix3 R = quatToMat(m_rigid_rot);
            const Vector3 rx = R.GetColumn(0), ry = R.GetColumn(1), rz = R.GetColumn(2);
            const Vector3 localTau(rx.dotProduct(tauBody), ry.dotProduct(tauBody), rz.dotProduct(tauBody));
            const Vector3 localW(rx.dotProduct(m_rigid_angvel), ry.dotProduct(m_rigid_angvel), rz.dotProduct(m_rigid_angvel));
            const Vector3 dWLocal = m_rigid_inv_inertia * (localTau - localW.crossProduct(m_rigid_inertia * localW));
            m_rigid_angvel += (R * dWLocal) * m_step_dt;
            const float wSq = m_rigid_angvel.squaredLength();
            if (wSq > 625.0f)
                m_rigid_angvel *= 25.0f * fast_invSqrt(wSq);

            m_rigid_vel += fBody * (m_rigid_inv_mass * m_step_dt);
            m_rigid_cm += m_rigid_vel * m_step_dt;

            const Quaternion wq(0.0f, m_rigid_angvel.x, m_rigid_angvel.y, m_rigid_angvel.z);
            const Quaternion dq = wq * m_rigid_rot;
            m_rigid_rot.w += 0.5f * m_step_dt * dq.w;
            m_rigid_rot.x += 0.5f * m_step_dt * dq.x;
            m_rigid_rot.y += 0.5f * m_step_dt * dq.y;
            m_rigid_rot.z += 0.5f * m_step_dt * dq.z;
            m_rigid_rot.normalise();

            const Matrix3 Rnew = quatToMat(m_rigid_rot);
            for (size_t k = 0; k < nRigid; ++k)
            {
                node_t& n = nodes[m_rigid_nodes[k]];
                const Vector3 rWorld = Rnew * m_rigid_local_offsets[k];
                n.RelPosition = m_rigid_cm + rWorld;
                n.AbsPosition = origin + n.RelPosition;
                n.Velocity = m_rigid_vel + m_rigid_angvel.crossProduct(rWorld);

                const Vector3& ap = n.AbsPosition;
                if (ap.x < minX) minX = ap.x;
                if (ap.x > maxX) maxX = ap.x;
                if (ap.y < minY) minY = ap.y;
                if (ap.y > maxY) maxY = ap.y;
                if (ap.z < minZ) minZ = ap.z;
                if (ap.z > maxZ) maxZ = ap.z;
            }

            ar_underwater_nodes = underwaterNodes;
            ar_in_water = (underwaterNodes > 0);
            ar_bounding_box = AxisAlignedBox(
                Vector3(minX - BOUNDING_BOX_PADDING, minY - BOUNDING_BOX_PADDING, minZ - BOUNDING_BOX_PADDING),
                Vector3(maxX + BOUNDING_BOX_PADDING, maxY + BOUNDING_BOX_PADDING, maxZ + BOUNDING_BOX_PADDING));
            return;
        }
    }

    const float dt = m_step_dt;
    for (NodeNum_t i = 0; i < numNodes; i++)
    {
        node_t& n = nodes[i];
        if (!n.nd_no_ground_contact && collisions)
        {
            const Vector3 oripos = n.AbsPosition;
            const bool gContact = collisions->groundCollisionFast(&n, dt);
            bool mContact = false;
            if (hasSafeBox && __builtin_expect(
                    oripos.x < safeMin.x || oripos.x > safeMax.x ||
                    oripos.y < safeMin.y || oripos.y > safeMax.y ||
                    oripos.z < safeMin.z || oripos.z > safeMax.z, 0))
            {
                hasSafeBox = false;
                skipStatic = false;
                m_skip_static_collisions = false;
                staticMaxY = 1e30f;
                m_static_max_y = 1e30f;
            }
            if (!skipStatic && oripos.y <= staticMaxY)
                mContact = collisions->nodeCollision(&n, dt);
            n.nd_has_ground_contact = (gContact || mContact);
            const bool wasDmg = n.nd_damaged;
            if (__builtin_expect(mContact, 0) && n.Velocity.squaredLength() > 48.0f)
                n.nd_damaged = true;
            if (__builtin_expect(gContact || mContact, 0) && !n.nd_tyre_node && !n.nd_rim_node && !n.nd_cinecam_node)
            {
                const float vSqC = n.Velocity.squaredLength();
                if (vSqC > 0.14f)
                {
                    const float spd = approx_sqrt(vSqC);
                    float scrAdd = Math::Clamp((spd - 0.30f) * (mContact ? 7.2f : 2.6f) * dt, 0.0f, 0.10f);
                    if (mContact && n.nd_scrape < 0.12f)
                        scrAdd = std::max(scrAdd, 0.045f);
                    if (scrAdd > 1e-5f)
                    {
                        n.nd_scrape = std::min(1.0f, n.nd_scrape + scrAdd);
                        const float stampRad = Math::Clamp(0.22f + (spd - 1.0f) * 0.015f, 0.22f, 0.38f);
                        RecordLocalScrape(static_cast<NodeNum_t>(i), n.AbsPosition, n.Velocity, scrAdd * 1.45f, stampRad);
                    }
                    if ((vSqC > 24.0f || (mContact && vSqC > 7.5f) || (!wasDmg && n.nd_damaged)) && ar_spark_events.size() < 20)
                    {
                        const uint8_t kind = (!wasDmg && n.nd_damaged) ? 2u : ((vSqC > 24.0f) ? 0u : 1u);
                        ar_spark_events.push_back({n.AbsPosition, n.Velocity, Math::Clamp((spd - 2.4f) * 0.10f, 0.20f, 1.0f), kind});
                    }
                }
            }
            if (__builtin_expect(n.nd_has_ground_contact || n.nd_has_mesh_contact, 0))
                n.RelPosition += n.AbsPosition - oripos;
        }

        const float invMass = n.inv_mass;
        if (__builtin_expect(i == camNode, 0))
            m_camera_gforces_accu += n.Forces * invMass;

        if (__builtin_expect(!n.nd_immovable, 1))
        {
            Vector3 dv = n.Forces * (invMass * dt);
            if (__builtin_expect(!std::isfinite(dv.x) || !std::isfinite(dv.y) || !std::isfinite(dv.z), 0))
            {
                dv = Vector3::ZERO;
            }
            else
            {
                // Per-substep delta-v guard (45 m/s in 0.5ms = 9,000 G): invisible to normal driving and
                // 300 km/h head-on crashes, while making mod-beam/contact runaway spikes mathematically impossible.
                constexpr float MAX_DV_SQ = 45.0f * 45.0f;
                const float dvSq = dv.squaredLength();
                if (__builtin_expect(dvSq > MAX_DV_SQ, 0))
                    dv *= 45.0f * fast_invSqrt(dvSq);
            }
            n.Velocity += dv;
            // Bleed extreme super-sonic numerical spin velocities (> 165 m/s = 594 km/h) so a snagged/damaged
            // mod vehicle can never gain infinite momentum and launch into orbit.
            const float postVSq = n.Velocity.squaredLength();
            if (__builtin_expect(postVSq > 165.0f * 165.0f, 0))
            {
                if (!std::isfinite(postVSq))
                    n.Velocity = Vector3::ZERO;
                else
                    n.Velocity *= std::max(0.88f, 165.0f * fast_invSqrt(postVSq));
            }
            n.RelPosition += n.Velocity * dt;
            n.AbsPosition = origin + n.RelPosition;
        }

        // Fused AABB update on the already-loaded L1 cache line!
        const Vector3& ap = n.AbsPosition;
        if (ap.x < minX) minX = ap.x;
        if (ap.x > maxX) maxX = ap.x;
        if (ap.y < minY) minY = ap.y;
        if (ap.y > maxY) maxY = ap.y;
        if (ap.z < minZ) minZ = ap.z;
        if (ap.z > maxZ) maxZ = ap.z;

        n.Forces = Vector3(0.0f, n.mass * gravity, 0.0f);

        const float vSq = n.Velocity.squaredLength();
        if (__builtin_expect(vSq > MAX_SPEED_SQ && !ar_ongoing_reset, 0))
        {
            SoftReset();
            return;
        }

        if (hasFusedrag)
        {
            n.Forces += fusedrag;
        }
        else if (aeroDrag && vSq > 1e-6f)
        {
            const Real approx_speed = approx_sqrt(vSq);
            const Real defdragxspeed = DEFAULT_DRAG * approx_speed;
            Vector3 drag = -defdragxspeed * n.Velocity;
            if (!ar_simplified_physics && vSq > 0.25f)
            {
                const Real maxtur = defdragxspeed * approx_speed * 0.005f;
                drag += maxtur * Vector3(frand_11(), frand_11(), frand_11());
            }
            n.Forces += drag;
        }

        // Authentic upstream Rigs of Rods water buoyancy & hydrodynamic drag (ActorForcesEuler.cpp:1675-1691)
        if (hasWater)
        {
            const float waveY = waterLine + 0.05f * std::sin(ap.x * 0.16f + waterTime * 1.4f) * std::cos(ap.z * 0.14f + waterTime * 1.1f);
            if (ap.y < waveY)
            {
                n.nd_under_water = true;
                underwaterNodes++;
                const float depth = waveY - ap.y;
                const float subm = Math::Clamp(depth * 4.0f, 0.0f, 1.0f);
                const Real approx_speed = approx_sqrt(vSq);
                // Turbulent + viscous water drag
                n.Forces -= ((DEFAULT_WATERDRAG * approx_speed + 12.0f) * subm) * n.Velocity;
                // Authentic RoR node buoyancy (dry_mass/15 or 'b' 10000N + tire air displacement)
                float buoyForce = n.buoyancy;
                if (n.nd_tyre_node)
                    buoyForce += n.mass * 4.5f;
                n.Forces.y += buoyForce * subm;
            }
            else
            {
                n.nd_under_water = false;
            }
        }
        else
        {
            n.nd_under_water = false;
        }
    }
    ar_underwater_nodes = underwaterNodes;
    ar_in_water = (underwaterNodes > 0);

    if (numNodes > 0)
    {
        ar_bounding_box = AxisAlignedBox(
            Vector3(minX - BOUNDING_BOX_PADDING, minY - BOUNDING_BOX_PADDING, minZ - BOUNDING_BOX_PADDING),
            Vector3(maxX + BOUNDING_BOX_PADDING, maxY + BOUNDING_BOX_PADDING, maxZ + BOUNDING_BOX_PADDING));
    }
    else
    {
        ar_bounding_box = AxisAlignedBox::BOX_NULL;
    }
}

void Actor::CalcFuseDrag()
{
    if (m_has_fusedrag && m_fusealge_front && m_fusealge_back && m_fusealge_width > 0.0f && ar_num_nodes > 0)
    {
        Vector3 wind = -m_fusealge_front->Velocity;
        float wspeed = wind.length();
        if (wspeed < 1e-4f)
        {
            ar_fusedrag = Vector3::ZERO;
            return;
        }
        Vector3 axis = m_fusealge_front->RelPosition - m_fusealge_back->RelPosition;
        float s = axis.length() * m_fusealge_width;
        float aoa = 0.0f;
        if (!axis.isZeroLength())
        {
            float cosA = Math::Clamp(axis.normalisedCopy().dotProduct(wind / wspeed), -1.0f, 1.0f);
            aoa = std::acos(cosA);
        }
        // Symmetric NACA0009 airfoil drag polar approximation (cd0 ~ 0.0052, peak ~ 1.4 at 90 deg)
        float sinA = std::sin(aoa);
        float cx = 0.0052f + 1.4f * sinA * sinA;

        float altitude = std::max(0.0f, m_fusealge_front->AbsPosition.y);
        float airpressure = 101325.0f * approx_pow(std::max(0.01f, 1.0f - 0.0065f * altitude / 288.1f), 5.24947f);
        float airdensity = airpressure * 0.0000120896f;

        ar_fusedrag = ((cx * s + m_fusealge_width * m_fusealge_width * 0.5f) * 0.5f * airdensity * wspeed / static_cast<float>(ar_num_nodes)) * wind;
    }
    else
    {
        ar_fusedrag = Vector3::ZERO;
    }
}

int Actor::GetInterAxleCount() const
{
    return m_num_axle_diffs - int(m_transfer_case && m_transfer_case->tr_ax_2 >= 0);
}

void Actor::CycleDifferentials(bool between_axles)
{
    const int count = between_axles ? GetInterAxleCount() : m_num_wheel_diffs;
    for (int i = 0; i < count; ++i)
        (between_axles ? m_axle_diffs[i] : m_wheel_diffs[i])->ToggleDifferentialMode();
}

bool Actor::CanToggleTransferMode() const
{
    return ar_engine && m_transfer_case && m_transfer_case->tr_2wd && m_transfer_case->tr_ax_2 >= 0;
}

bool Actor::CanToggleTransferRange() const
{
    return ar_engine && m_transfer_case && m_transfer_case->tr_gear_ratios.size() > 1 &&
           (m_transfer_case->tr_4wd_mode || m_transfer_case->tr_2wd_lo);
}

void Actor::ApplyTransferDrive()
{
    for (int i = 0; i < ar_num_wheels; ++i) ar_wheels[i].wh_propulsed = WheelPropulsion::NONE;
    auto driveAxle = [&](int axle) {
        const auto& diff = *m_wheel_diffs[axle];
        ar_wheels[diff.di_idx_1].wh_propulsed = WheelPropulsion::FORWARD;
        ar_wheels[diff.di_idx_2].wh_propulsed = WheelPropulsion::FORWARD;
    };
    driveAxle(m_transfer_case->tr_ax_1);
    if (m_transfer_case->tr_4wd_mode) driveAxle(m_transfer_case->tr_ax_2);
    m_num_proped_wheels = 0;
    for (int i = 0; i < ar_num_wheels; ++i)
        if (ar_wheels[i].wh_propulsed != WheelPropulsion::NONE) m_proped_wheel_pairs[m_num_proped_wheels++] = i;
}

void Actor::ToggleTransferMode()
{
    if (!CanToggleTransferMode()) return;
    auto& tc = *m_transfer_case;
    if (tc.tr_4wd_mode && !tc.tr_2wd_lo && tc.tr_gear_ratios.front() != 1.f)
    {
        auto& ratios = tc.tr_gear_ratios;
        std::rotate(ratios.begin(), std::find(ratios.begin(), ratios.end(), 1.f), ratios.end());
        ar_engine->setTCaseRatio(1.f);
    }
    tc.tr_4wd_mode = !tc.tr_4wd_mode;
    m_axle_diffs[GetInterAxleCount()]->di_delta_rotation = 0.f;
    ApplyTransferDrive();
}

void Actor::ToggleTransferRange()
{
    if (!CanToggleTransferRange()) return;
    auto& ratios = m_transfer_case->tr_gear_ratios;
    std::rotate(ratios.begin(), ratios.begin() + 1, ratios.end());
    ar_engine->setTCaseRatio(ratios.front());
}

void Actor::CalcDifferentials()
{
    if (ar_exploded)
    {
        for (int i = 0; i < ar_num_wheels; i++)
        {
            ar_wheels[i].wh_torque = 0.0f;
            ar_wheels[i].wh_speed = 0.0f;
            ar_wheels[i].wh_avg_speed = 0.0f;
        }
        return;
    }
    if (ar_engine && m_num_proped_wheels > 0)
    {
        float torque = (ar_engine->getTorque() * m_tune_power_mul) / static_cast<float>(m_num_proped_wheels);
        if (m_has_axles_section) torque *= 2.0f;
        for (int i = 0; i < ar_num_wheels; i++)
        {
            if (ar_wheels[i].wh_propulsed != WheelPropulsion::NONE && !ar_wheels[i].wh_is_detached)
                ar_wheels[i].wh_torque += torque;
        }
    }

    const int activeAxleDiffs = GetInterAxleCount() + int(m_transfer_case && m_transfer_case->tr_4wd_mode);
    for (int i = 0; i < activeAxleDiffs; ++i)
    {
        const auto& a = *m_wheel_diffs[m_axle_diffs[i]->di_idx_1];
        const auto& b = *m_wheel_diffs[m_axle_diffs[i]->di_idx_2];
        if (ar_wheels[a.di_idx_1].wh_is_detached && ar_wheels[a.di_idx_2].wh_is_detached)
        {
            ar_wheels[a.di_idx_1].wh_speed = ar_wheels[b.di_idx_1].wh_speed;
            ar_wheels[a.di_idx_2].wh_speed = ar_wheels[b.di_idx_2].wh_speed;
        }
        if (ar_wheels[b.di_idx_1].wh_is_detached && ar_wheels[b.di_idx_2].wh_is_detached)
        {
            ar_wheels[b.di_idx_1].wh_speed = ar_wheels[a.di_idx_1].wh_speed;
            ar_wheels[b.di_idx_2].wh_speed = ar_wheels[a.di_idx_2].wh_speed;
        }
    }
    for (int i = 0; i < m_num_wheel_diffs; i++)
    {
        wheel_t* axle_wheels[2] = {&ar_wheels[m_wheel_diffs[i]->di_idx_1], &ar_wheels[m_wheel_diffs[i]->di_idx_2]};
        if (axle_wheels[0]->wh_is_detached) axle_wheels[0]->wh_speed = axle_wheels[1]->wh_speed;
        if (axle_wheels[1]->wh_is_detached) axle_wheels[1]->wh_speed = axle_wheels[0]->wh_speed;
    }

    for (int i = 0; i < activeAxleDiffs; i++)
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
            m_step_dt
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
            m_step_dt,
            std::min(axle_wheels[0]->wh_mass * axle_wheels[0]->wh_radius, axle_wheels[1]->wh_mass * axle_wheels[1]->wh_radius)
        };
        m_wheel_diffs[i]->CalcAxleTorque(diff_data);
        m_wheel_diffs[i]->di_delta_rotation = diff_data.delta_rotation;
        ar_wheels[m_wheel_diffs[i]->di_idx_1].wh_torque = diff_data.out_torque[0];
        ar_wheels[m_wheel_diffs[i]->di_idx_2].wh_torque = diff_data.out_torque[1];
    }
}

void Actor::CalcWheels(bool doUpdate, int num_steps)
{
    tc_timer += m_step_dt;
    alb_timer += m_step_dt;
    if (alb_timer >= alb_pulse_time) { alb_timer = 0.0f; alb_pulse_state = !alb_pulse_state; }
    if (tc_timer >= tc_pulse_time) { tc_timer = 0.0f; tc_pulse_state = !tc_pulse_state; }

    m_antilockbrake = false;
    m_tractioncontrol = false;
    ar_wheel_spin = 0.0f;
    ar_wheel_speed = 0.0f;
    if (ar_exploded)
        return;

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
        if (ar_wheels[i].wh_num_nodes <= 0 || !ar_wheels[i].wh_axis_node_0 || !ar_wheels[i].wh_axis_node_1)
            continue;

        Vector3 axisRaw = ar_wheels[i].wh_axis_node_1->RelPosition - ar_wheels[i].wh_axis_node_0->RelPosition;
        float axisLen = axisRaw.length();

        // Detect physically sheared hub / torn axle half-shaft (mod vehicles without explicit detacher_group):
        // Compare live axis length against TRUE physical hub width (wh_phys_width, NOT normalized wh_width=1.0!)
        // so narrow flexbodywheels/wheels2 (< 0.42m wide) NEVER falsely detach!
        bool hubSheared = (axisLen < 0.04f);
        const float refHubWidth = (ar_wheels[i].wh_phys_width > 0.04f) ? ar_wheels[i].wh_phys_width : ar_wheels[i].wh_width;
        if (!hubSheared && refHubWidth > 0.06f &&
            (axisLen < refHubWidth * 0.42f || axisLen > refHubWidth * 1.85f))
        {
            hubSheared = true;
        }
        if (!hubSheared && !ar_wheels[i].wh_is_detached &&
            GetNumActiveConnectedBeams(ar_wheels[i].wh_axis_node_0->pos) <= 2 &&
            GetNumActiveConnectedBeams(ar_wheels[i].wh_axis_node_1->pos) <= 2)
        {
            hubSheared = true;
        }
        if (hubSheared)
            ar_wheels[i].wh_is_detached = true;

        if (ar_wheels[i].wh_is_detached || axisLen < 0.04f)
        {
            // Detached or sheared-hub wheel: cut engine torque & smoothly spin down rim nodes (Newton's 3rd Law)
            ar_wheels[i].wh_torque = 0.0f;
            ar_wheels[i].wh_last_torque = 0.0f;
            ar_wheels[i].wh_last_retorque = 0.0f;
            ar_wheels[i].wh_speed *= 0.988f;
            ar_wheels[i].wh_avg_speed *= 0.988f;
            if (axisLen >= 0.01f)
            {
                const Vector3 dAxis = axisRaw / axisLen;
                for (int j = 0; j < ar_wheels[i].wh_num_nodes; j++)
                {
                    node_t* outer_node = ar_wheels[i].wh_nodes[j];
                    node_t* inner_node = (j % 2) ? ar_wheels[i].wh_axis_node_1 : ar_wheels[i].wh_axis_node_0;
                    Vector3 rad = outer_node->RelPosition - inner_node->RelPosition;
                    float rl = rad.length();
                    if (rl > 1e-4f)
                    {
                        Vector3 dDir = dAxis.crossProduct(rad) * (1.0f / rl);
                        float vTan = (outer_node->Velocity - inner_node->Velocity).dotProduct(dDir);
                        const Vector3 dampVec = dDir * (outer_node->mass * vTan * (3.2f / (1.0f + 3.2f * m_step_dt)));
                        outer_node->Forces -= dampVec;
                        inner_node->Forces += dampVec;
                    }
                }
            }
            continue;
        }

        const Vector3 axis = axisRaw / axisLen;
        float relspeed = ar_nodes[0].Velocity.dotProduct(dirVec);
        float curspeed = std::fabs(relspeed);
        float wheel_slip = std::fabs(ar_wheels[i].wh_speed - relspeed) / std::max(1.0f, curspeed);

        // High-speed steering-knuckle yaw shimmy damper (pure Newton's 3rd Law force couple on wheel axis nodes):
        // Eliminates violent FWD / high-speed wheel hop & steering wobble during 60+ km/h turns without slowing steering!
        if (curspeed > 4.5f && m_step_dt > 1e-6f && ar_num_nodes > 2)
        {
            const Vector3 upVec = GetUp();
            Vector3 yawDir = upVec.crossProduct(axis);
            const float ydLen = yawDir.normalise();
            if (ydLen > 0.25f)
            {
                float chassisYawRate = 0.0f;
                const int nF = (ar_main_camera_node_pos >= 0 && ar_main_camera_node_pos < ar_num_nodes) ? ar_main_camera_node_pos : 0;
                const int nB = (ar_main_camera_node_dir >= 0 && ar_main_camera_node_dir < ar_num_nodes && ar_main_camera_node_dir != nF) ? ar_main_camera_node_dir : 1;
                const Vector3 dCh = ar_nodes[nF].RelPosition - ar_nodes[nB].RelPosition;
                const float dChLen = dCh.length();
                if (dChLen > 0.25f)
                {
                    Vector3 rCh = dCh.crossProduct(upVec);
                    if (rCh.normalise() > 0.25f)
                        chassisYawRate = -(ar_nodes[nF].Velocity - ar_nodes[nB].Velocity).dotProduct(rCh) / dChLen;
                }
                const Vector3 vAxRel = ar_wheels[i].wh_axis_node_1->Velocity - ar_wheels[i].wh_axis_node_0->Velocity;
                const float vShimmy = vAxRel.dotProduct(yawDir) - chassisYawRate * axisLen;
                const float speedBlend = Math::Clamp((curspeed - 4.5f) / 11.0f, 0.0f, 1.0f);
                const float m0 = std::max(1.0f, ar_wheels[i].wh_axis_node_0->mass);
                const float m1 = std::max(1.0f, ar_wheels[i].wh_axis_node_1->mass);
                const float mEff = (m0 * m1) / (m0 + m1);
                // Safe viscous couple rate (well below explicit Euler stability ceiling 0.5 * mEff / dt)
                const float cShimmy = speedBlend * (0.14f * mEff / m_step_dt);
                const float fShimmy = Math::Clamp(cShimmy * vShimmy, -0.22f * mEff * std::fabs(vShimmy) / m_step_dt, 0.22f * mEff * std::fabs(vShimmy) / m_step_dt);
                const Vector3 fCouple = yawDir * fShimmy;
                ar_wheels[i].wh_axis_node_0->Forces += fCouple;
                ar_wheels[i].wh_axis_node_1->Forces -= fCouple;
            }
        }

        const float curThrottle = ar_engine ? ar_engine->getAcc() : 0.0f;
        const bool severelyWreckedIdle = (curThrottle < 0.02f) &&
            (ar_radiator_damage > 0.45f || ar_engine_damage > 0.50f || IsWheelShredded(i) ||
             (GetUp().y < 0.35f) || (curspeed < 2.2f && std::fabs(ar_wheels[i].wh_speed) > 2.6f));
        // Detect perched / airborne wheel spinning freely on a stationary or damaged vehicle with no gas!
        bool wheelHasTerrainGround = false;
        for (int j = 0; j < ar_wheels[i].wh_num_nodes; ++j)
        {
            const node_t* wn = ar_wheels[i].wh_nodes[j];
            if (wn && (wn->nd_has_ground_contact || (wn->nd_has_mesh_contact && wn->nd_last_collision_gm != &ar_submesh_ground_model)))
            {
                wheelHasTerrainGround = true;
                break;
            }
        }
        const bool perchedIdleSpin = (curThrottle < 0.02f) && (curspeed < 1.8f) &&
            (!wheelHasTerrainGround || ar_wheels[i].debug_force.length() < 320.0f) &&
            (std::fabs(ar_wheels[i].wh_speed) > 1.2f);
        // Cut residual automatic idle creep torque when:
        // 1) Foot brake is held with no throttle on a stopped/crawling car, OR
        // 2) Vehicle suffered a heavy wreck / rollover / shredded tyre and driver is NOT pressing gas, OR
        // 3) One wheel is perched/airborne on a bump/rock while stationary with no throttle (prevents endless free-spin + smoke!).
        if ((ar_brake > 0.20f && curThrottle < 0.05f && curspeed < 2.0f) || severelyWreckedIdle || perchedIdleSpin)
        {
            ar_wheels[i].wh_torque = 0.0f;
        }
        // Guard against runaway high-RPM wheel spin (> 120 m/s ~ 432 km/h tangential)
        if (std::fabs(ar_wheels[i].wh_speed) > 120.0f)
        {
            if (ar_wheels[i].wh_torque * ar_wheels[i].wh_speed > 0.0f)
                ar_wheels[i].wh_torque = 0.0f;
        }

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

        bool brakeApplied = false;
        float totalBrakeCap = 0.0f;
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
                brakeApplied = true;
                float adbrake = abrake + dbrake;
                if (alb_mode && curspeed > alb_minspeed && curspeed > std::fabs(ar_wheels[i].wh_speed) && adbrake > 0.0f && wheel_slip > 0.25f)
                {
                    if (alb_pulse_state)
                        ar_wheels[i].wh_alb_coef = std::pow(std::fabs(ar_wheels[i].wh_speed) / std::max(0.01f, curspeed), alb_ratio);
                    adbrake *= ar_wheels[i].wh_alb_coef;
                    m_antilockbrake = true;
                }

                totalBrakeCap = adbrake + hbrake;
                // Avoid opposite-sign wh_speed vs wh_avg_speed canceling brake torque to zero after a crash kick!
                const float effBrakeSpd = (ar_wheels[i].wh_speed * ar_wheels[i].wh_avg_speed >= 0.0f)
                    ? ar_wheels[i].wh_avg_speed
                    : ar_wheels[i].wh_speed;
                const float maxRetorque = std::max(5000.0f, totalBrakeCap * 2.0f);
                const float safeRetorque = Math::Clamp(ar_wheels[i].wh_last_retorque, -maxRetorque, maxRetorque);
                float force = -effBrakeSpd * ar_wheels[i].wh_radius * ar_wheels[i].wh_mass / m_step_dt;
                force -= safeRetorque;
                if (ar_wheels[i].wh_speed > 0.0f)
                    ar_wheels[i].wh_torque += Math::Clamp(force, -totalBrakeCap, 0.0f);
                else
                    ar_wheels[i].wh_torque += Math::Clamp(force, 0.0f, +totalBrakeCap);
            }
            else
            {
                ar_wheels[i].wh_alb_coef = 1.0f;
            }
        }

        if (num_steps > 0)
            ar_wheels[i].debug_torque += ar_wheels[i].wh_torque / static_cast<float>(num_steps);

        // Emergency viscous brake assist when firmly braking a stationary/crashed vehicle with a runaway wheel
        // (also catches quirky mod wheels with wh_braking == NONE that got kicked into endless spin during a wreck).
        const bool stationaryRunawayBrake = (ar_brake > 0.25f || ar_parking_brake) && (curspeed < 1.5f) && (std::fabs(ar_wheels[i].wh_speed) > 1.5f);
        const float minSafeR = std::max(0.08f, ar_wheels[i].wh_radius * 0.35f);
        const float axis_precalc = ar_wheels[i].wh_torque / static_cast<Real>(ar_wheels[i].wh_num_nodes);
        float expected_wheel_speed = ar_wheels[i].wh_speed;
        ar_wheels[i].wh_speed = 0.0f;

        Real contact_counter = 0.0f;
        Vector3 slip = Vector3::ZERO;
        Vector3 force = Vector3::ZERO;
        float radiusSum = 0.0f;

        for (int j = 0; j < ar_wheels[i].wh_num_nodes; j++)
        {
            node_t* outer_node = ar_wheels[i].wh_nodes[j];
            node_t* inner_node = (j % 2) ? ar_wheels[i].wh_axis_node_1 : ar_wheels[i].wh_axis_node_0;

            Vector3 radius = outer_node->RelPosition - inner_node->RelPosition;
            float rlen = radius.length();
            radiusSum += rlen;
            if (rlen < 1e-4f)
                continue;
            const float invDirLen = 1.0f / rlen;
            const float safeTorqueInvR = 1.0f / std::max(rlen, minSafeR);
            if (ar_wheels[i].wh_propulsed == WheelPropulsion::BACKWARD)
                radius = -radius;

            Vector3 dir = axis.crossProduct(radius) * invDirLen;
            outer_node->Forces += dir * (axis_precalc * safeTorqueInvR);
            const float vTan = (outer_node->Velocity - inner_node->Velocity).dotProduct(dir);
            ar_wheels[i].wh_speed += vTan;

            // Zero drag during normal driving/idle; ONLY damp extreme runaway spin (> 125 m/s),
            // actively braked stationary/crashed wheels, or a perched/wrecked wheel spinning hands-free!
            float spinDampRate = 0.0f;
            if (std::fabs(vTan) > 125.0f)
                spinDampRate = 25.0f;
            else if (stationaryRunawayBrake)
                spinDampRate = (brakeApplied ? 14.0f : 8.0f);
            else if ((severelyWreckedIdle && std::fabs(vTan) > 1.8f) || (perchedIdleSpin && std::fabs(vTan) > 0.8f))
                spinDampRate = 9.0f;
            if (spinDampRate > 0.0f && std::fabs(vTan) > 0.02f)
            {
                const Vector3 dampVec = dir * (outer_node->mass * vTan * (spinDampRate / (1.0f + spinDampRate * m_step_dt)));
                outer_node->Forces -= dampVec;
                inner_node->Forces += dampVec;
            }

            // Tire carcass envelope containment (prevents individual tread nodes from inverting inside the rim
            // or jetting outward into stretched polygon spikes on hard ramp landings / blowouts!)
            if (!ar_wheels[i].wh_is_detached && ar_wheels[i].wh_radius > 0.14f)
            {
                const float maxAllowedR = ar_wheels[i].wh_radius * 1.24f;
                const float minAllowedR = std::max(0.06f, (ar_wheels[i].wh_rim_radius > 0.05f ? ar_wheels[i].wh_rim_radius : ar_wheels[i].wh_radius * 0.55f) * 0.70f);
                if (rlen > maxAllowedR || rlen < minAllowedR)
                {
                    const Vector3 radUnit = radius * invDirLen;
                    const float targetR = Math::Clamp(rlen, minAllowedR, maxAllowedR);
                    const Vector3 corr = radUnit * (targetR - rlen) * 0.35f;
                    outer_node->RelPosition += corr;
                    outer_node->AbsPosition += corr;
                    const float vRad = (outer_node->Velocity - inner_node->Velocity).dotProduct(radUnit);
                    if ((rlen > maxAllowedR && vRad > 0.0f) || (rlen < minAllowedR && vRad < 0.0f))
                        outer_node->Velocity -= radUnit * (vRad * 0.55f);
                }
            }

            if (outer_node->nd_has_ground_contact || outer_node->nd_has_mesh_contact)
            {
                contact_counter += 1.0f;
                float force_ratio = outer_node->nd_last_collision_force.length();
                slip += outer_node->nd_last_collision_slip * force_ratio;
                force += outer_node->nd_last_collision_force;
            }
        }
        // If wheel geometry collapsed catastrophically in a crash, disconnect half-shaft so it never spins up the car!
        const float avgR = radiusSum / static_cast<float>(ar_wheels[i].wh_num_nodes);
        if (ar_wheels[i].wh_radius > 0.12f && (avgR < ar_wheels[i].wh_radius * 0.62f || avgR > ar_wheels[i].wh_radius * 1.55f))
        {
            ar_wheels[i].wh_is_detached = true;
            ar_wheels[i].wh_torque = 0.0f;
            ar_wheels[i].wh_speed *= 0.90f;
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
        ar_wheels[i].wh_net_rp += (ar_wheels[i].wh_speed / std::max(0.05f, ar_wheels[i].wh_radius)) * m_step_dt;
        // Exact upstream Rigs of Rods (ActorForcesEuler.cpp:494-495):
        // Intentionally overestimate average wheel speed (~10x at steady state) so braking & handbrake
        // force reaches full clamping torque cleanly down to 0 km/h without creeping!
        ar_wheels[i].wh_avg_speed = ar_wheels[i].wh_avg_speed * 0.99f + ar_wheels[i].wh_speed * 0.1f;
        if (num_steps > 0)
            ar_wheels[i].debug_rpm += RAD_PER_SEC_TO_RPM * ar_wheels[i].wh_speed / std::max(0.05f, ar_wheels[i].wh_radius) / static_cast<float>(num_steps);

        if (ar_wheels[i].wh_propulsed == WheelPropulsion::FORWARD && m_num_proped_wheels > 0)
        {
            float speedacc = ar_wheels[i].wh_speed / static_cast<float>(m_num_proped_wheels);
            ar_wheel_speed += speedacc;
            ar_wheel_spin += speedacc / std::max(0.05f, ar_wheels[i].wh_radius);
        }

        expected_wheel_speed += ((ar_wheels[i].wh_last_torque / std::max(0.05f, ar_wheels[i].wh_radius)) / std::max(1.0f, ar_wheels[i].wh_mass)) * m_step_dt;
        const float maxRetorqueStore = std::max(10000.0f, (ar_brake_force + m_handbrake_force) * 2.5f);
        ar_wheels[i].wh_last_retorque = Math::Clamp(
            ar_wheels[i].wh_mass * (ar_wheels[i].wh_speed - expected_wheel_speed) / m_step_dt,
            -maxRetorqueStore, maxRetorqueStore);

        Vector3 rradius = ar_wheels[i].wh_arm_node->RelPosition - ar_wheels[i].wh_near_attach_node->RelPosition;
        Vector3 radius = Plane(axis, ar_wheels[i].wh_near_attach_node->RelPosition).projectVector(rradius);
        float offset = (rradius - radius).length();
        Real rlen = radius.normalise();
        if (rlen > 0.08f && offset * 2.0f < rlen && std::fabs(ar_wheels[i].wh_torque) > 0.01f)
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
            m_stabilizer_shock_ratio += static_cast<float>(m_stabilizer_shock_request) * m_step_dt * STAB_RATE;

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
        m_stabilizer_shock_sleep -= m_step_dt * static_cast<float>(num_steps);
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
            ar_hydro_dir_state += (10.0f / smoothing) * m_step_dt * rate;
        }
        else
        {
            const float sens = Math::Clamp(ar_steering_sensitivity, 0.5f, 2.0f);
            if (ar_hydro_dir_command != 0.0f)
            {
                // Responsive touch/keyboard steering with smooth speed damping (never stalls at highway speed)
                float rate = ar_hydro_speed_coupling_enabled
                    ? std::max(1.35f, 3.4f / (1.0f + std::abs(ar_wheel_speed) * 0.045f))
                    : 3.4f;
                rate *= sens;
                const float step = m_step_dt * rate;
                if (ar_hydro_dir_state > ar_hydro_dir_command)
                    ar_hydro_dir_state = std::max(ar_hydro_dir_command, ar_hydro_dir_state - step);
                else
                    ar_hydro_dir_state = std::min(ar_hydro_dir_command, ar_hydro_dir_state + step);
            }
            else
            {
                // Smooth self-centering only when steering input is released
                const float dirdelta = m_step_dt * (2.4f * sens);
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
            cstate = hydrobeam.hb_inertia.CalcCmdKeyDelay(cstate, m_step_dt);
            if (!(hydrobeam.hb_flags & HYDRO_FLAG_SPEED) && !hydrobeam.hb_anim_flags)
                ar_hydro_dir_wheel_display = cstate;
            float factor = 1.0f - cstate * hydrobeam.hb_speed;
            beam_t& b = ar_beams[hydrobeam.hb_beam_index];
            const float prevL = b.L;
            const float newL = hydrobeam.hb_ref_length * factor;
            b.L = newL;

            // Physical hydraulic steering damper (Newton's 3rd Law) for steering hydros:
            // Many classic RoR cars (e.g. Accord FWD: k=20M, d=750 -> zeta=0.024) are severely underdamped,
            // causing violent front-wheel steering shimmy/oscillation when turning at 60+ km/h.
            // Damping ONLY (vRel - vCmd) adds ZERO resistance to intentional steering while killing shimmy!
            if ((hydrobeam.hb_flags & (HYDRO_FLAG_DIR | HYDRO_FLAG_SPEED)) &&
                !b.bm_broken && !b.bm_disabled && b.p1 && b.p2 && m_step_dt > 1e-6f)
            {
                const Vector3 dv = b.p2->RelPosition - b.p1->RelPosition;
                const float lenSq = dv.squaredLength();
                if (lenSq > 1e-6f)
                {
                    const float invLen = 1.0f / std::sqrt(lenSq);
                    const Vector3 uDir = dv * invLen;
                    const float vRel = (b.p2->Velocity - b.p1->Velocity).dotProduct(uDir);
                    const float vCmd = (newL - prevL) / m_step_dt;
                    const float vErr = vRel - vCmd;
                    const float m1 = std::max(0.5f, b.p1->mass);
                    const float m2 = std::max(0.5f, b.p2->mass);
                    const float mEff = (m1 * m2) / (m1 + m2);
                    const float dCrit = 2.0f * std::sqrt(std::max(1.0f, b.k * mEff));
                    const float dSafeCap = 0.24f * mEff / m_step_dt;
                    const float dTarget = std::min(0.45f * dCrit, dSafeCap);
                    const float extraD = std::max(0.0f, dTarget - b.d);
                    if (extraD > 1.0f && std::fabs(vErr) > 1e-4f)
                    {
                        const float maxF = 0.28f * mEff * std::fabs(vErr) / m_step_dt;
                        const float fDamp = Math::Clamp(extraD * vErr, -maxF, maxF);
                        const Vector3 fVec = uDir * fDamp;
                        b.p1->Forces += fVec;
                        b.p2->Forces -= fVec;
                    }
                }
            }
        }
    }
}

void Actor::CalcCommands(bool /*doUpdate*/)
{
    if (!ar_triggers.empty() || !ar_animators.empty())
        CalcTriggersAndAnimators();
    if (!m_has_command_beams) return;

    // Track smooth chassis forward velocity & acceleration for realistic open-door inertial & airflow closing!
    const Vector3 chassisFwd = GetDirection();
    const Vector3 chassisUp = GetUp();
    const Vector3 chassisVel = (ar_nodes && ar_num_nodes > 0)
        ? ar_nodes[ar_main_camera_node_pos < ar_num_nodes ? ar_main_camera_node_pos : 0].Velocity
        : Vector3::ZERO;
    const float curFwdVel = chassisVel.dotProduct(chassisFwd);
    const float rawFwdAccel = (m_step_dt > 1e-6f) ? ((curFwdVel - m_prev_fwd_vel) / m_step_dt) : 0.0f;
    m_prev_fwd_vel = curFwdVel;
    m_smooth_fwd_accel += (Math::Clamp(rawFwdAccel, -35.0f, 35.0f) - m_smooth_fwd_accel) * std::min(1.0f, m_step_dt * 12.0f);

    if (ar_engine)
        ar_engine_hydraulics_ready = ar_engine->getRPM() > ar_engine->getIdleRPM() * 0.95f;
    else
        ar_engine_hydraulics_ready = true;

    float crankfactor = 1.0f;
    if (ar_engine)
        crankfactor = ar_engine->getCrankFactor();
    if (ar_driveable == MACHINE)
        crankfactor = 2.0f;

    // 1. Reset auto_move_lock and update command values/edge states (exact upstream RoR)
    for (int i = 1; i <= MAX_COMMANDS; i++)
    {
        for (auto& cmd_beam : ar_command_key[i].beams)
            if (cmd_beam.cmb_state) cmd_beam.cmb_state->auto_move_lock = false;
    }

    for (int i = 1; i <= MAX_COMMANDS; i++)
    {
        auto& ck = ar_command_key[i];
        if (ck.beams.empty() && ck.rotators.empty()) continue;

        float oldValue = ck.commandValue;
        ck.commandValue = std::max(ck.playerInputValue, ck.triggerInputValue);
        ck.triggerInputValue = 0.0f;

        if (ck.commandValue > 0.01f && oldValue < 0.01f) ck.commandValueState = 1;
        else if (ck.commandValue < 0.01f && oldValue > 0.01f) ck.commandValueState = -1;

        for (auto& cmd_beam : ck.beams)
        {
            if (ck.commandValue >= 0.5f && cmd_beam.cmb_state)
            {
                cmd_beam.cmb_state->auto_move_lock = true;
                if (cmd_beam.cmb_is_autocentering)
                    cmd_beam.cmb_state->auto_moving_mode = 0;
            }
        }
    }

    // 2. Process command beams & rotators with authentic upstream RoR physics
    for (int i = 1; i <= MAX_COMMANDS; i++)
    {
        auto& ck = ar_command_key[i];
        if (ck.beams.empty() && ck.rotators.empty()) continue;

        for (auto& cmd_beam : ck.beams)
        {
            const int bbeam = cmd_beam.cmb_beam_index;
            if (bbeam < 0 || bbeam >= ar_num_beams || ar_beams[bbeam].bm_disabled || !cmd_beam.cmb_state)
                continue;
            if (ar_beams[bbeam].refL <= 1e-5f || ar_beams[bbeam].L <= 1e-5f)
                continue;

            const int bbeam_dir = cmd_beam.cmb_is_contraction ? -1 : 1;
            float cf_local = cmd_beam.cmb_is_force_restricted ? std::min(crankfactor, 1.0f) : crankfactor;
            float v = ck.commandValue;

            if (cmd_beam.cmb_is_autocentering && !cmd_beam.cmb_state->auto_move_lock)
            {
                float current = ar_beams[bbeam].L / ar_beams[bbeam].refL;
                if (std::fabs(current - cmd_beam.cmb_center_length) < 0.0005f)
                {
                    cmd_beam.cmb_state->auto_moving_mode = 0;
                }
                else
                {
                    int prevMode = cmd_beam.cmb_state->auto_moving_mode;
                    cmd_beam.cmb_state->auto_moving_mode = (current > cmd_beam.cmb_center_length) ? -1 : 1;
                    if (prevMode != 0 && prevMode != cmd_beam.cmb_state->auto_moving_mode)
                    {
                        ar_beams[bbeam].L = cmd_beam.cmb_center_length * ar_beams[bbeam].refL;
                        cmd_beam.cmb_state->auto_moving_mode = 0;
                    }
                }
            }

            float clen = ar_beams[bbeam].L / ar_beams[bbeam].refL;
            const bool withinLimit = (bbeam_dir > 0 && clen < cmd_beam.cmb_boundary_length) ||
                                     (bbeam_dir < 0 && clen > cmd_beam.cmb_boundary_length);
            if (withinLimit)
            {
                if (cmd_beam.cmb_is_1press_center)
                {
                    if (bbeam_dir * cmd_beam.cmb_state->auto_moving_mode > 0 &&
                        bbeam_dir * clen > bbeam_dir * cmd_beam.cmb_center_length &&
                        !cmd_beam.cmb_state->pressed_center_mode)
                    {
                        cmd_beam.cmb_state->pressed_center_mode = true;
                        cmd_beam.cmb_state->auto_moving_mode = 0;
                    }
                    else if (bbeam_dir * cmd_beam.cmb_state->auto_moving_mode < 0 &&
                             bbeam_dir * clen > bbeam_dir * cmd_beam.cmb_center_length &&
                             cmd_beam.cmb_state->pressed_center_mode)
                    {
                        cmd_beam.cmb_state->pressed_center_mode = false;
                    }
                }

                if (cmd_beam.cmb_is_1press || cmd_beam.cmb_is_1press_center)
                {
                    const bool key = (v > 0.5f);
                    if (bbeam_dir * cmd_beam.cmb_state->auto_moving_mode <= 0 && key)
                        cmd_beam.cmb_state->auto_moving_mode = static_cast<int8_t>(bbeam_dir * 1);
                    else if (cmd_beam.cmb_state->auto_moving_mode == bbeam_dir * 1 && !key)
                        cmd_beam.cmb_state->auto_moving_mode = static_cast<int8_t>(bbeam_dir * 2);
                    else if (cmd_beam.cmb_state->auto_moving_mode == bbeam_dir * 2 && key)
                        cmd_beam.cmb_state->auto_moving_mode = static_cast<int8_t>(bbeam_dir * 3);
                    else if (cmd_beam.cmb_state->auto_moving_mode == bbeam_dir * 3 && !key)
                        cmd_beam.cmb_state->auto_moving_mode = 0;
                }

                v = ck.command_inertia.CalcCmdKeyDelay(v, m_step_dt);
                if (bbeam_dir * cmd_beam.cmb_state->auto_moving_mode > 0)
                    v = 1.0f;

                if (cmd_beam.cmb_needs_engine && ((ar_engine && !ar_engine->isRunning()) || !ar_engine_hydraulics_ready))
                    continue;

                if (v > 0.0f)
                {
                    float cf = (cmd_beam.cmb_engine_coupling > 0.0f) ? cf_local : 1.0f;
                    ar_beams[bbeam].L *= (1.0f + static_cast<float>(bbeam_dir) * cmd_beam.cmb_speed * v * cf * m_step_dt / ar_beams[bbeam].L);
                    ar_beams[bbeam].L = std::max(MIN_BEAM_LENGTH, ar_beams[bbeam].L);
                }
            }
            else if ((cmd_beam.cmb_is_1press || cmd_beam.cmb_is_1press_center) &&
                     bbeam_dir * cmd_beam.cmb_state->auto_moving_mode > 0)
            {
                cmd_beam.cmb_state->auto_moving_mode = 0;
            }

            // Realistic soft-body physics for open automotive doors / panels (1press non-hydraulic panels):
            // 1. Forward acceleration inertia + aerodynamic airflow + rollover tilt smoothly swing & slam open doors shut!
            // 2. Direct impact forces exceeding resting preload push open doors closed.
            // 3. Catching/wedging an open door against a wall, pillar, or car cleanly rips the door off its hinges
            //    (with sparks & paint chips!) so the vehicle NEVER gets stuck!
            if ((cmd_beam.cmb_is_1press || cmd_beam.cmb_is_1press_center) &&
                !cmd_beam.cmb_needs_engine &&
                ar_driveable != MACHINE &&
                !cmd_beam.cmb_is_contraction)
            {
                beam_t& pb = ar_beams[bbeam];
                auto& st = *cmd_beam.cmb_state;
                const float openOffset = pb.L - pb.refL;
                const bool isActivelyDriven = (st.auto_moving_mode != 0) || st.auto_move_lock || (ck.commandValue >= 0.05f);
                if (isActivelyDriven || std::fabs(openOffset) <= 0.03f * pb.refL)
                {
                    st.swing_vel = 0.0f;
                    st.snag_accum = 0.0f;
                    if (pb.p1 && pb.p2)
                    {
                        st.rest_err_smooth = pb.p1->RelPosition.distance(pb.p2->RelPosition) - pb.L;
                        st.has_rest_err = true;
                    }
                }
                else if (pb.p1 && pb.p2)
                {
                    const Vector3 bVec = pb.p2->RelPosition - pb.p1->RelPosition;
                    const float curL = bVec.length();
                    const Vector3 bDir = (curL > 1e-4f) ? (bVec / curL) : Vector3::UNIT_X;
                    const float relVelAlong = (pb.p2->Velocity - pb.p1->Velocity).dotProduct(bDir);
                    const float err = curL - pb.L;
                    if (!st.has_rest_err)
                    {
                        st.rest_err_smooth = err;
                        st.has_rest_err = true;
                    }
                    // Only check genuine external mesh/wall contact on the smaller/movable door endpoint
                    // (NEVER treat chassis ground contact or parked static preload as a door snag!).
                    node_t* doorNode = pb.p2;
                    if (pb.p1->pos >= 0 && pb.p2->pos >= 0 &&
                        pb.p1->pos < static_cast<int>(ar_node_to_node_connections.size()) &&
                        pb.p2->pos < static_cast<int>(ar_node_to_node_connections.size()))
                    {
                        const size_t deg1 = ar_node_to_node_connections[static_cast<size_t>(pb.p1->pos)].size();
                        const size_t deg2 = ar_node_to_node_connections[static_cast<size_t>(pb.p2->pos)].size();
                        if (deg1 < deg2 && !pb.p1->nd_tyre_node)
                            doorNode = pb.p1;
                    }
                    bool doorWallHit = doorNode->nd_has_mesh_contact;
                    if (!doorWallHit && doorNode->pos >= 0 && doorNode->pos < static_cast<int>(ar_node_to_node_connections.size()))
                    {
                        for (int nb : ar_node_to_node_connections[static_cast<size_t>(doorNode->pos)])
                        {
                            if (nb >= 0 && nb < ar_num_nodes && nb != pb.p1->pos && nb != pb.p2->pos && !ar_nodes[nb].nd_tyre_node)
                            {
                                if (ar_nodes[nb].nd_has_mesh_contact)
                                {
                                    doorWallHit = true;
                                    break;
                                }
                            }
                        }
                    }
                    if (!doorWallHit && std::fabs(curFwdVel) < 0.6f && std::fabs(m_smooth_fwd_accel) < 0.8f && std::fabs(relVelAlong) < 0.25f)
                        st.rest_err_smooth += (err - st.rest_err_smooth) * std::min(1.0f, m_step_dt * 3.5f);

                    const float dynErr = err - st.rest_err_smooth;
                    const float dynForceN = std::fabs(dynErr) * pb.k;
                    const float openSign = (openOffset > 0.0f) ? 1.0f : -1.0f;
                    const float relCloseVel = -relVelAlong * openSign; // > 0 when door is moving toward closed
                    const float relOpenVel  =  relVelAlong * openSign; // > 0 when door is forced further open
                    const bool pushingClosed = (dynErr * openSign) < 0.0f;
                    const bool pryingOpen = (dynErr * openSign) > 0.0f;
                    const float minLimCheck = std::min(1.0f, cmd_beam.cmb_boundary_length) * pb.refL;
                    const float maxLimCheck = std::max(1.0f, cmd_beam.cmb_boundary_length) * pb.refL;
                    const bool hyperExtended = (openSign > 0.0f) ? (curL > maxLimCheck + 0.020f) : (curL < minLimCheck - 0.020f);

                    // --- A. Genuine wall/pillar snag or violent outward pry past open stop -> rip ONLY isolated door off hinges ---
                    // Never tear doors while parked, entering the vehicle, or under normal static beam preload!
                    bool shouldTear = false;
                    const float absCarSpd = std::fabs(curFwdVel);
                    if (absCarSpd > 2.2f && doorWallHit && pryingOpen && dynForceN > 9500.0f && hyperExtended)
                        st.snag_accum += (4.5f + dynForceN / 4000.0f) * m_step_dt;
                    else if (relOpenVel > 2.6f || (pryingOpen && dynForceN > 9500.0f && (hyperExtended || relOpenVel > 1.2f)))
                        st.snag_accum += 0.48f;
                    else
                        st.snag_accum = std::max(0.0f, st.snag_accum - 2.5f * m_step_dt);

                    if (st.snag_accum >= 0.45f || pb.bm_broken)
                        shouldTear = true;

                    if (shouldTear)
                    {
                        TearOffPanelForBeam(bbeam);
                        st.swing_vel = 0.0f;
                        st.snag_accum = 0.0f;
                    }
                    else
                    {
                        // --- B. Forward acceleration inertia + aerodynamic airflow + rollover tilt + Newtonian impact slamming shut! ---
                        // Direct Newtonian impact momentum transfer: hitting an open door inward transfers its real closing velocity!
                        if (relCloseVel > 0.85f && (pushingClosed || dynForceN > 900.0f))
                            st.swing_vel = std::max(st.swing_vel, std::min(relCloseVel * 0.72f, 1.85f));

                        float closeAccel = 0.0f;
                        // Brisk forward acceleration swings front-hinged open door backward = CLOSED!
                        if (m_smooth_fwd_accel > 1.5f)
                            closeAccel += (m_smooth_fwd_accel - 1.5f) * 0.55f;
                        // Aerodynamic ram-air pressure past ~12 km/h (3.3 m/s) pushes open door closed!
                        if (curFwdVel > 3.3f)
                            closeAccel += (curFwdVel - 3.3f) * curFwdVel * 0.022f;
                        // Rollover / strong side tilt gravity
                        if (chassisUp.y < 0.84f)
                            closeAccel += (0.84f - chassisUp.y) * 2.8f;
                        // Sustained inward push exceeding check-strap detent
                        const float impactThresh = (std::fabs(curFwdVel) >= 1.8f || chassisUp.y < 0.88f) ? 650.0f : 1550.0f;
                        if (pushingClosed && dynForceN > impactThresh)
                            closeAccel += std::min((dynForceN - impactThresh) / 420.0f, 10.0f);

                        if (closeAccel > 0.30f)
                        {
                            st.swing_vel += (closeAccel - 0.25f) * m_step_dt;
                        }
                        else if (st.swing_vel > 0.0f)
                        {
                            st.swing_vel = std::max(0.0f, st.swing_vel - 1.45f * m_step_dt);
                        }
                        // Realistic actuator closing speed cap (<= 1.65 m/s) + smooth cushion near latch so
                        // slamming open doors shut NEVER shock-loads or breaks hinge/pillar beams!
                        st.swing_vel = Math::Clamp(st.swing_vel, 0.0f, 1.65f);

                        if (st.swing_vel > 0.01f)
                        {
                            const float minLim = std::min(1.0f, cmd_beam.cmb_boundary_length) * pb.refL;
                            const float maxLim = std::max(1.0f, cmd_beam.cmb_boundary_length) * pb.refL;
                            const float distToLatch = std::fabs(pb.L - pb.refL);
                            const float latchScale = (distToLatch < 0.08f * pb.refL) ? Math::Clamp(distToLatch / (0.08f * pb.refL), 0.25f, 1.0f) : 1.0f;
                            pb.L = Math::Clamp(pb.L - openSign * st.swing_vel * latchScale * m_step_dt, minLim, maxLim);
                            if (std::fabs(pb.L - pb.refL) <= 0.005f * pb.refL)
                            {
                                pb.L = pb.refL;
                                st.swing_vel = 0.0f;
                                st.snag_accum = 0.0f;
                            }
                        }
                    }
                }
            }
        }

        // Authentic upstream RoR rotator angle integration (ActorForcesEuler.cpp:1024-1051)
        for (int rotRef : ck.rotators)
        {
            const int rota = std::abs(rotRef) - 1;
            if (rota < 0 || rota >= ar_num_rotators) continue;
            if (ar_rotators[rota].needs_engine && ((ar_engine && !ar_engine->isRunning()) || !ar_engine_hydraulics_ready))
                continue;
            float v = ck.rotator_inertia.CalcCmdKeyDelay(ck.commandValue, m_step_dt);
            float cf = (ar_rotators[rota].engine_coupling > 0.0f) ? crankfactor : 1.0f;
            if (rotRef > 0)
                ar_rotators[rota].angle += ar_rotators[rota].rate * v * cf * m_step_dt;
            else
                ar_rotators[rota].angle -= ar_rotators[rota].rate * v * cf * m_step_dt;
            ar_rotators[rota].debug_rate = ar_rotators[rota].rate * v * cf;
        }
    }

    // 3. Authentic upstream RoR rotator torque forces (ActorForcesEuler.cpp:1078-1118)
    for (int i = 0; i < ar_num_rotators; ++i)
    {
        rotator_t& rot = ar_rotators[i];
        Vector3 ax1 = ar_nodes[rot.axis1].RelPosition;
        Vector3 ax2 = ar_nodes[rot.axis2].RelPosition;
        Vector3 axis = ax1 - ax2;
        if (axis.squaredLength() < 1e-8f) continue;
        axis.normalise();
        rot.debug_aerror = 0.0f;
        for (int k = 0; k < 2; ++k)
        {
            Vector3 d1 = ax1 - ar_nodes[rot.nodes1[k]].RelPosition;
            Vector3 d2 = ax2 - ar_nodes[rot.nodes2[k]].RelPosition;
            Vector3 ref1 = d1 - axis * d1.dotProduct(axis);
            Vector3 ref2 = d2 - axis * d2.dotProduct(axis);
            float ref1len = ref1.normalise();
            float ref2len = ref2.normalise();
            if (ref1len <= 1e-6f || ref2len <= 1e-6f) continue;
            Vector3 th1 = Quaternion(Radian(rot.angle + Math::HALF_PI), axis) * ref1;
            float dp = Math::Clamp(th1.dotProduct(ref2), -1.0f, 1.0f);
            float aerror = std::asin(dp);
            rot.debug_aerror += 0.5f * aerror;
            float rigidity = rot.force;
            Vector3 dir1 = ref1.crossProduct(axis);
            Vector3 dir2 = ref2.crossProduct(axis);
            if (ref1len <= rot.tolerance) ref1len = 0.0f;
            if (ref2len <= rot.tolerance) ref2len = 0.0f;
            ar_nodes[rot.nodes1[k    ]].Forces += (aerror * ref1len * rigidity) * dir1;
            ar_nodes[rot.nodes2[k    ]].Forces -= (aerror * ref2len * rigidity) * dir2;
            ar_nodes[rot.nodes1[k + 2]].Forces -= (aerror * ref1len * rigidity) * dir1;
            ar_nodes[rot.nodes2[k + 2]].Forces += (aerror * ref2len * rigidity) * dir2;
        }
    }
}

void Actor::CalcSlideNodes()
{
    if (ar_slidenodes.empty() || !ar_nodes) return;

    for (auto& sn : ar_slidenodes)
    {
        if (sn.broken || sn.slideNode < 0 || sn.slideNode >= ar_num_nodes || sn.railNodes.size() < 2)
            continue;
        node_t& snode = ar_nodes[sn.slideNode];

        // Find closest point on polyline rail
        float bestDistSq = std::numeric_limits<float>::max();
        Vector3 bestClosest = snode.RelPosition;
        NodeNum_t bestA = sn.railNodes[0];
        NodeNum_t bestB = sn.railNodes[1];
        float bestT = 0.0f;

        for (size_t ri = 0; ri + 1 < sn.railNodes.size(); ++ri)
        {
            NodeNum_t na = sn.railNodes[ri];
            NodeNum_t nb = sn.railNodes[ri + 1];
            if (na < 0 || na >= ar_num_nodes || nb < 0 || nb >= ar_num_nodes) continue;
            const Vector3& pa = ar_nodes[na].RelPosition;
            const Vector3& pb = ar_nodes[nb].RelPosition;
            const Vector3 ab = pb - pa;
            const float abLenSq = ab.squaredLength();
            if (abLenSq < 1e-8f) continue;
            float t = Math::Clamp((snode.RelPosition - pa).dotProduct(ab) / abLenSq, 0.0f, 1.0f);
            Vector3 q = pa + ab * t;
            float dSq = (snode.RelPosition - q).squaredLength();
            if (dSq < bestDistSq)
            {
                bestDistSq = dSq;
                bestClosest = q;
                bestA = na;
                bestB = nb;
                bestT = t;
            }
        }

        if (bestDistSq == std::numeric_limits<float>::max()) continue;
        node_t& nA = ar_nodes[bestA];
        node_t& nB = ar_nodes[bestB];

        // Stability-clamped stiff spring-damper keeping slide node constrained onto the rail segment.
        // Uses true 2-body reduced mass so light door/rail nodes (~10 kg with concurrent structural beams)
        // never hit explicit-Euler oscillation while still holding <1 mm deflection under load.
        const float railMass = std::max(5.0f, nA.mass * (1.0f - bestT) + nB.mass * bestT);
        const float nodeMass = std::max(5.0f, snode.mass);
        const float reducedMass = (nodeMass * railMass) / std::max(1.0f, nodeMass + railMass);
        const float maxStableK = 0.06f * reducedMass / (m_step_dt * m_step_dt);
        const float k = std::min(sn.spring, maxStableK);
        const float d = 0.90f * std::sqrt(k * reducedMass);

        const Vector3 disp = bestClosest - snode.RelPosition;
        const Vector3 railVel = nA.Velocity * (1.0f - bestT) + nB.Velocity * bestT;
        const Vector3 relVel = railVel - snode.Velocity;
        // Project relative velocity perpendicular to rail tangent so node slides freely along rail!
        Vector3 railDir = nB.RelPosition - nA.RelPosition;
        const float rLenSq = railDir.squaredLength();
        Vector3 perpRelVel = relVel;
        if (rLenSq > 1e-8f)
        {
            railDir *= fast_invSqrt(rLenSq);
            perpRelVel -= railDir * relVel.dotProduct(railDir);
        }

        const Vector3 force = disp * k + perpRelVel * d;
        if (sn.breakForce > 0.0f && force.squaredLength() > sn.breakForce * sn.breakForce)
        {
            sn.broken = true;
            continue;
        }
        snode.Forces += force;
        nA.Forces -= force * (1.0f - bestT);
        nB.Forces -= force * bestT;
    }
}

void Actor::CalcTruckEngine(bool doUpdate)
{
    if (ar_engine)
    {
        if (ar_cc_enabled)
        {
            if (!ar_engine->isRunning() || ar_brake > 0.12f || ar_parking_brake || ar_engine->getGear() < 0)
            {
                ar_cc_enabled = false;
                ar_cc_integral = 0.0f;
                ar_engine->autoSetAcc(m_user_throttle);
            }
            else if (doUpdate)
            {
                const float curSpeed = std::max(GetSpeedMs(), std::fabs(ar_wheel_speed));
                const float err = ar_cc_target_speed_ms - curSpeed;
                ar_cc_integral = Math::Clamp(ar_cc_integral + err * 0.012f, -0.22f, 0.58f);
                const float ccAcc = Math::Clamp(0.14f + err * 0.42f + ar_cc_integral, 0.0f, 1.0f);
                ar_engine->autoSetAcc(std::max(m_user_throttle, ccAcc));
            }
        }
        ar_engine->UpdateEngine(m_step_dt, doUpdate ? 1 : 0);
    }
}

template<bool coarse, bool rigidMode>
void Actor::CalcBeams(bool trigger_hooks)
{
    beam_t* __restrict beams = ar_beams;
    const int numBeams = ar_num_beams;
    const bool useActiveList = rigidMode && m_rigid_active;
    const int iterCount = useActiveList ? static_cast<int>(m_rigid_active_beams.size()) : numBeams;

    for (int idx = 0; idx < iterCount; idx++)
    {
        if (!useActiveList && idx + 4 < iterCount)
            __builtin_prefetch(&beams[idx + 4], 0, 1);
        const int i = useActiveList ? m_rigid_active_beams[idx] : idx;
        beam_t& b = beams[i];
        if (__builtin_expect(b.bm_disabled || b.bm_inter_actor, 0))
            continue;

        node_t* p1 = b.p1;
        node_t* p2 = b.p2;
        const Vector3 dis = p1->RelPosition - p2->RelPosition;
        Real dislen = dis.squaredLength();
        if (__builtin_expect(dislen < 1e-10f, 0))
            continue;
        const Real inverted_dislen = fast_invSqrt(dislen);
        dislen *= inverted_dislen;

        const Real difftoBeamL = dislen - b.L;
        Real k = b.k;
        Real d = b.d;
        const float v = (p1->Velocity - p2->Velocity).dotProduct(dis) * inverted_dislen;

        if (__builtin_expect(b.bounded != NOSHOCK, 0))
        {
            if (b.bounded == SHOCK1)
            {
                float interp_ratio = 0.0f;
                if (difftoBeamL > b.longbound * b.L)
                    interp_ratio = difftoBeamL - b.longbound * b.L;
                else if (difftoBeamL < -b.shortbound * b.L)
                    interp_ratio = -difftoBeamL - b.shortbound * b.L;

                if (interp_ratio != 0.0f)
                {
                    float tspring = DEFAULT_SPRING;
                    float tdamp = DEFAULT_DAMP;
                    if (b.bm_type == BEAM_HYDRO && b.shock)
                    {
                        tspring = b.shock->sbd_spring;
                        tdamp = b.shock->sbd_damp;
                    }
                    k += (tspring - k) * interp_ratio;
                    d += (tdamp - d) * interp_ratio;
                }
            }
            else if (b.bounded == SHOCK2)
            {
                this->CalcShocks2(i, difftoBeamL, k, d, v);
            }
            else if (b.bounded == SHOCK3)
            {
                this->CalcShocks3(i, difftoBeamL, k, d, v);
            }
            else if (b.bounded == SUPPORTBEAM)
            {
                if (difftoBeamL > 0.0f)
                {
                    k = 0.0f;
                    d *= 0.1f;
                    float break_limit = (b.longbound > 0.0f) ? b.longbound : SUPPORT_BEAM_LIMIT_DEFAULT;
                    if constexpr (!rigidMode)
                    {
                        if (difftoBeamL > b.L * break_limit)
                        {
                            b.bm_broken = true;
                            b.bm_disabled = true;
                        }
                    }
                }
            }
            else if (b.bounded == ROPE)
            {
                if (difftoBeamL < 0.0f)
                {
                    k = 0.0f;
                    d *= 0.1f;
                }
            }

            if (trigger_hooks && b.bm_type == BEAM_HYDRO)
            {
                b.debug_k = k * std::abs(difftoBeamL);
                b.debug_d = d * std::abs(v);
                b.debug_v = std::abs(v);
            }
        }

        if constexpr (coarse)
        {
            const float cap = m_beam_step_cap[i];
            if (__builtin_expect(cap > 0.0f, 0))
            {
                const float elastic = m_step_dt * m_step_dt * std::abs(k);
                const float damping = 2.0f * m_step_dt * std::abs(d);
                if (elastic + damping > cap)
                {
                    const float elasticBudget = cap - std::min(0.25f * cap, damping);
                    const float ks = (elastic > elasticBudget && elastic > 0.0f) ? (elasticBudget / elastic) : 1.0f;
                    k *= ks;
                    if (damping > 0.0f)
                        d *= std::min(1.0f, (cap - ks * elastic) / damping);
                }
            }
            else
            {
                k *= m_beam_step_scale[i].x;
                d *= m_beam_step_scale[i].y;
            }
        }
        // Stability guards for pathological mod beams ONLY (very high k / d on very light node pairs).
        // Regular beams use the exact upstream RoR force `-k * diff - d * v` (ActorForcesEuler.cpp CalcBeams).
        //  - spring: symplectic-Euler CFL ceiling, k <= 0.85 / (invMu * dt^2)
        //  - damper: explicit damping over-corrects (reverses the relative velocity within one step) once
        //    d * dt * invMu > 1, so d is capped at the per-step critical value there. Default beams
        //    (d = 12000, nodes >= minimass 50 kg) sit at d*dt*invMu = 0.24 and are never touched.
        //  Whole-node overload (many stiff beams on one light node) is handled by the per-node limiter built in
        //  SetPhysicsStep() (m_beam_step_scale / m_beam_step_cap).
        const float invMu = (p1->nd_immovable ? 0.0f : p1->inv_mass) + (p2->nd_immovable ? 0.0f : p2->inv_mass);
        float dEff = d;
        if (invMu > 1e-6f)
        {
            const float kCflMax = 0.85f / (invMu * m_step_dt * m_step_dt);
            if (__builtin_expect(k > kCflMax, 0))
                k = kCflMax;
            const float dCrit = 1.0f / (m_step_dt * invMu);
            if (__builtin_expect(dEff > dCrit, 0))
                dEff = dCrit;
        }
        float slen = -k * difftoBeamL - dEff * v;
        if (__builtin_expect(trigger_hooks, 0))
            b.stress = slen;

        if constexpr (!rigidMode)
        {
            float len = std::abs(slen);
            if (__builtin_expect(len > b.minmaxposnegstress, 0))
        {
            if (b.bm_type == BEAM_NORMAL && b.bounded != SHOCK1 && k != 0.0f)
            {
                if (slen > b.maxposstress && difftoBeamL < 0.0f)
                {
                    Real yield_length = b.maxposstress / k;
                    Real deform = difftoBeamL + yield_length * (1.0f - b.plastic_coef);
                    Real Lold = b.L;
                    b.L += deform;
                    b.L = std::max(MIN_BEAM_LENGTH, b.L);
                    if (std::fabs(b.L - b.refL) > 0.055f)
                    {
                        p1->nd_damaged = true;
                        p2->nd_damaged = true;
                    }
                    slen = slen - (slen - b.maxposstress) * 0.5f;
                    len = slen;
                    if (b.L > 0.0f && Lold > b.L)
                    {
                        b.maxposstress *= Lold / b.L;
                        b.minmaxposnegstress = std::min(b.maxposstress, -b.maxnegstress);
                        b.minmaxposnegstress = std::min(b.minmaxposnegstress, b.strength);
                    }
                }
                else if (slen < b.maxnegstress && difftoBeamL > 0.0f)
                {
                    Real yield_length = b.maxnegstress / k;
                    Real deform = difftoBeamL + yield_length * (1.0f - b.plastic_coef);
                    Real Lold = b.L;
                    b.L += deform;
                    if (std::fabs(b.L - b.refL) > 0.055f)
                    {
                        p1->nd_damaged = true;
                        p2->nd_damaged = true;
                    }
                    slen = slen - (slen - b.maxnegstress) * 0.5f;
                    len = -slen;
                    if (Lold > 0.0f && b.L > Lold)
                    {
                        b.maxnegstress *= b.L / Lold;
                        b.minmaxposnegstress = std::min(b.maxposstress, -b.maxnegstress);
                        b.minmaxposnegstress = std::min(b.minmaxposnegstress, b.strength);
                    }
                    b.strength -= deform * k;
                }
            }

            if (len > b.strength)
            {
                if (!((p1->nd_cab_node && GetNumActiveConnectedBeams(p1->pos) < 3) ||
                      (p2->nd_cab_node && GetNumActiveConnectedBeams(p2->pos) < 3)))
                {
                    slen = 0.0f;
                    b.bm_broken = true;
                    b.bm_disabled = true;
                    p1->nd_damaged = true;
                    p2->nd_damaged = true;

                    if (b.detacher_group > 0)
                    {
                        for (int j = 0; j < numBeams; j++)
                        {
                            if (std::abs(beams[j].detacher_group) == b.detacher_group)
                            {
                                beams[j].bm_broken = true;
                                beams[j].bm_disabled = true;
                            }
                        }
                        for (const wheeldetacher_t& wd : ar_wheeldetachers)
                        {
                            if (wd.wd_detacher_group == b.detacher_group)
                                ar_wheels[wd.wd_wheel_id].wh_is_detached = true;
                        }
                    }
                }
                else
                {
                    b.strength = 2.0f * b.minmaxposnegstress;
                }
            }
            }
        }

        const Vector3 f = dis * (slen * inverted_dislen);
        p1->Forces += f;
        p2->Forces -= f;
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

    if (!ar_simplified_physics && m_intra_point_col_detector)
    {
        // UpdateIntraPoint() is invoked lazily inside ResolveIntraActorCollisions()
        // ONLY on substeps where at least 1 collcab actually executes a query!
        ResolveIntraActorCollisions(
            m_step_dt,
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
    // Use the fixed load-time chassis node set so flexing chassis nodes NEVER pop in/out of a radius
    // threshold and cause forward/backward camera jitter on long heavy machines (graders, dozers, semis).
    // Only exclude nodes that broke away far (> 25m) from the primary camera frame during a crash!
    Vector3 aposition = Vector3::ZERO;
    int count = 0;
    if (!ar_chassis_center_nodes.empty() && ar_main_camera_node_pos >= 0 && ar_main_camera_node_pos < ar_num_nodes)
    {
        const Vector3 camRef = ar_nodes[ar_main_camera_node_pos].AbsPosition;
        constexpr float DETACH_LIMIT_SQ = 25.0f * 25.0f;
        for (NodeNum_t n : ar_chassis_center_nodes)
        {
            if (n < 0 || n >= ar_num_nodes) continue;
            if (ar_nodes[n].AbsPosition.squaredDistance(camRef) <= DETACH_LIMIT_SQ)
            {
                aposition += ar_nodes[n].AbsPosition;
                count++;
            }
        }
    }
    if (count == 0)
    {
        for (int n = 0; n < ar_num_nodes; n++)
        {
            if (ar_nodes[n].nd_no_ground_contact) continue;
            aposition += ar_nodes[n].AbsPosition;
            count++;
        }
    }
    if (count > 0)
        m_avg_node_position = aposition / static_cast<float>(count);
    else
        m_avg_node_position = ar_nodes[0].AbsPosition;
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
        if (m_rigid_active)
            m_rigid_cm -= offset;
    }
}

Vector3 Actor::GetOrbitCenter() const
{
    if (ar_orbit_nodes.empty()) return GetPosition();
    float x[9]{}, y[9]{}, z[9]{};
    const int count = static_cast<int>(std::min(ar_orbit_nodes.size(), std::size(x)));
    for (int i = 0; i < count; ++i)
    {
        const auto& p = ar_nodes[ar_orbit_nodes[i]].AbsPosition;
        x[i] = p.x; y[i] = p.y; z[i] = p.z;
    }
    auto median = [count](float* v) {
        float* mid = v + count / 2;
        std::nth_element(v, mid, v + count);
        return count % 2 ? *mid : 0.5f * (*mid + *std::max_element(v, mid));
    };
    return Vector3(median(x), median(y), median(z));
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
    return ar_camera_up_sign * up.normalisedCopy();
}

float Actor::GetRotation() const
{
    Vector3 dir = GetDirection();
    return std::atan2(dir.dotProduct(Vector3::UNIT_X), dir.dotProduct(-Vector3::UNIT_Z));
}

float Actor::GetSpeedMs() const
{
    if (m_lite.active)
        return m_lite.vel.length();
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
        ar_nodes[i].AbsPosition = m_spawn_position + (m_spawn_rotation * ar_initial_node_positions[i]);
        ar_nodes[i].RelPosition = ar_nodes[i].AbsPosition - ar_origin;
        ar_nodes[i].Velocity = Vector3::ZERO;
        ar_nodes[i].Forces = Vector3::ZERO;
        ar_nodes[i].nd_has_ground_contact = false;
        ar_nodes[i].nd_has_mesh_contact = false;
        ar_nodes[i].nd_damaged = false;
        ar_nodes[i].nd_under_water = false;
        if (i < static_cast<int>(ar_initial_node_no_ground_contact.size()))
            ar_nodes[i].nd_no_ground_contact = (ar_initial_node_no_ground_contact[i] != 0);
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
        ar_wheels[i].wh_tc_coef = 1.f;
        ar_wheels[i].wh_alb_coef = 1.f;
    }
    for (int i = 0; i < m_num_wheel_diffs; ++i)
        m_wheel_diffs[i]->di_delta_rotation = 0.f;
    for (int i = 0; i < m_num_axle_diffs; ++i)
        m_axle_diffs[i]->di_delta_rotation = 0.f;
    if (ar_engine)
    {
        ar_engine->setWheelSpin(0.f);
        ar_engine->setDamagePowerScale(1.0f);
        ar_engine->setEngineDestroyed(false);
    }
    ar_engine_damage = 0.0f;
    ar_radiator_damage = 0.0f;
    ar_fuel_tank_damage = 0.0f;
    ar_oil_level = 1.0f;
    ar_coolant_level = 1.0f;
    ar_fuel_level = 1.0f;
    ar_engine_temp_c = s_thermal_cfg.normal_temp_c;
    ar_residual_heat = 0.0f;
    ar_coolant_pressure = 0.0f;
    ar_coolant_leak_flow = 0.0f;
    ar_thermal_wear = 0.0f;
    ar_oil_seize_progress = 0.0f;
    ar_oil_pressure_low = false;
    ar_engine_seized = false;
    ar_seize_sound_pending = false;
    ar_fire_intensity = 0.0f;
    ar_fire_risk = 0.0f;
    ar_fuel_tank_heat = 0.0f;
    ar_fire_timer = 0.0f;
    ar_fire_burn_rem = 0.0f;
    ar_fire_zone = 0;
    ar_exploded = false;
    m_recent_impact_heat = 0.0f;
    m_prev_broken_for_fire = 0;
    m_prev_deformed_for_fire = 0;
    ar_explosion_events.clear();
    std::fill_n(ar_intra_collcabrate, MAX_CABS, collcab_rate_t{});
    std::fill_n(ar_inter_collcabrate, MAX_CABS, collcab_rate_t{});
    ar_hydro_dir_command = 0.0f;
    ar_hydro_dir_state = 0.0f;
    ar_brake = 0.0f;
    ar_cc_enabled = false;
    ar_cc_integral = 0.0f;
    m_user_throttle = 0.0f;
    for (int i = 0; i < ar_num_nodes; ++i)
    {
        ar_nodes[i].nd_scrape = 0.0f;
        ar_nodes[i].nd_scrape_dir_x = 1.0f;
        ar_nodes[i].nd_scrape_dir_y = 0.0f;
    }
    m_pending_scrapes.clear();
    RepairTyres();
    ar_spark_events.clear();
    m_rigid_dirty = true;
    m_lite.dirty = true;
    m_panel_open_mask = 0;
    ResetLiteDamage();
    ar_wheel_speed = 0.0f;
    ar_wheel_spin = 0.0f;
    ar_avg_wheel_speed = 0.0f;
    ar_fusedrag = Vector3::ZERO;
    ar_underwater_nodes = 0;
    ar_in_water = false;
    tc_timer = 0.0f;
    alb_timer = 0.0f;
    for (int i = 1; i <= MAX_COMMANDS; ++i)
    {
        ar_command_key[i].playerInputValue = 0.0f;
        ar_command_key[i].triggerInputValue = 0.0f;
        ar_command_key[i].commandValue = 0.0f;
        ar_command_key[i].commandValueState = 0;
        for (auto& cb : ar_command_key[i].beams)
        {
            if (cb.cmb_state)
            {
                cb.cmb_state->auto_moving_mode = 0;
                cb.cmb_state->pressed_center_mode = false;
                cb.cmb_state->auto_move_lock = false;
            }
        }
    }
    for (int i = 0; i < ar_num_rotators; ++i)
    {
        ar_rotators[i].angle = 0.0f;
        ar_rotators[i].debug_rate = 0.0f;
        ar_rotators[i].debug_aerror = 0.0f;
    }
    for (auto& sn : ar_slidenodes)
        sn.broken = false;
    if (ar_engine) ar_engine->startEngine();
    CalculateAveragePosition();
    UpdateBoundingBoxes();
    for (auto& fb : ar_flexbodies) fb.Reset(*this);
    for (auto& wv : ar_wheel_visuals) wv.UpdateTire(*this);
    ar_ongoing_reset = false;
}

Actor::EngineThermalConfig Actor::s_thermal_cfg{};

void Actor::LoadThermalConfig(const std::string& cfgText)
{
    EngineThermalConfig cfg{};
    std::istringstream iss(cfgText);
    std::string line;
    auto trim = [](std::string s) {
        size_t a = s.find_first_not_of(" \t\r\n");
        if (a == std::string::npos) return std::string();
        size_t b = s.find_last_not_of(" \t\r\n");
        return s.substr(a, b - a + 1);
    };
    while (std::getline(iss, line))
    {
        size_t hash = line.find('#');
        if (hash != std::string::npos) line = line.substr(0, hash);
        size_t eq = line.find('=');
        if (eq == std::string::npos) continue;
        std::string key = trim(line.substr(0, eq));
        std::string valStr = trim(line.substr(eq + 1));
        if (key.empty() || valStr.empty()) continue;
        char* endPtr = nullptr;
        float v = std::strtof(valStr.c_str(), &endPtr);
        if (endPtr == valStr.c_str()) continue;

        if (key == "ambient_temp_c") cfg.ambient_temp_c = v;
        else if (key == "normal_temp_c") cfg.normal_temp_c = v;
        else if (key == "thermostat_open_c") cfg.thermostat_open_c = v;
        else if (key == "thermostat_full_c") cfg.thermostat_full_c = v;
        else if (key == "steam_temp_c") cfg.steam_temp_c = v;
        else if (key == "boil_temp_c") cfg.boil_temp_c = v;
        else if (key == "overheat_power_start_c") cfg.overheat_power_start_c = v;
        else if (key == "overheat_wear_start_c") cfg.overheat_wear_start_c = v;
        else if (key == "max_temp_c") cfg.max_temp_c = v;
        else if (key == "heat_idle_c_per_s") cfg.heat_idle_c_per_s = v;
        else if (key == "heat_load_c_per_s") cfg.heat_load_c_per_s = v;
        else if (key == "heat_rpm2_c_per_s") cfg.heat_rpm2_c_per_s = v;
        else if (key == "heat_low_oil_mult") cfg.heat_low_oil_mult = v;
        else if (key == "heat_eng_dmg_mult") cfg.heat_eng_dmg_mult = v;
        else if (key == "heat_fire_c_per_s") cfg.heat_fire_c_per_s = v;
        else if (key == "residual_heat_charge_rate") cfg.residual_heat_charge_rate = v;
        else if (key == "residual_heat_release_rate") cfg.residual_heat_release_rate = v;
        else if (key == "residual_heat_max_c_per_s") cfg.residual_heat_max_c_per_s = v;
        else if (key == "rad_cool_coeff") cfg.rad_cool_coeff = v;
        else if (key == "rad_cool_engine_off_factor") cfg.rad_cool_engine_off_factor = v;
        else if (key == "passive_cool_running") cfg.passive_cool_running = v;
        else if (key == "passive_cool_off") cfg.passive_cool_off = v;
        else if (key == "airflow_base") cfg.airflow_base = v;
        else if (key == "airflow_speed_gain") cfg.airflow_speed_gain = v;
        else if (key == "airflow_ref_speed_ms") cfg.airflow_ref_speed_ms = std::max(1.0f, v);
        else if (key == "rad_beam_strain_thresh") cfg.rad_beam_strain_thresh = v;
        else if (key == "rad_beam_strain_scale") cfg.rad_beam_strain_scale = v;
        else if (key == "rad_damage_leak_thresh") cfg.rad_damage_leak_thresh = v;
        else if (key == "coolant_pump_idle_pressure") cfg.coolant_pump_idle_pressure = v;
        else if (key == "coolant_pump_rpm_pressure") cfg.coolant_pump_rpm_pressure = v;
        else if (key == "coolant_thermal_pressure_gain") cfg.coolant_thermal_pressure_gain = v;
        else if (key == "coolant_pressure_rise_rate") cfg.coolant_pressure_rise_rate = v;
        else if (key == "coolant_pressure_decay_rate") cfg.coolant_pressure_decay_rate = v;
        else if (key == "coolant_leak_min_rate") cfg.coolant_leak_min_rate = v;
        else if (key == "coolant_leak_max_rate") cfg.coolant_leak_max_rate = v;
        else if (key == "coolant_boil_rate") cfg.coolant_boil_rate = v;
        else if (key == "oil_damage_leak_thresh") cfg.oil_damage_leak_thresh = v;
        else if (key == "oil_leak_min_rate") cfg.oil_leak_min_rate = v;
        else if (key == "oil_leak_max_rate") cfg.oil_leak_max_rate = v;
        else if (key == "fuel_damage_leak_thresh") cfg.fuel_damage_leak_thresh = v;
        else if (key == "fuel_leak_min_rate") cfg.fuel_leak_min_rate = v;
        else if (key == "fuel_leak_max_rate") cfg.fuel_leak_max_rate = v;
        else if (key == "overheat_power_drop_max") cfg.overheat_power_drop_max = v;
        else if (key == "thermal_wear_power_drop_max") cfg.thermal_wear_power_drop_max = v;
        else if (key == "thermal_wear_base_rate") cfg.thermal_wear_base_rate = v;
        else if (key == "thermal_wear_temp_gain") cfg.thermal_wear_temp_gain = v;
        else if (key == "thermal_wear_rpm_gain") cfg.thermal_wear_rpm_gain = v;
        else if (key == "oil_seize_idle_rate") cfg.oil_seize_idle_rate = v;
        else if (key == "oil_seize_rpm2_rate") cfg.oil_seize_rpm2_rate = v;
        else if (key == "fire_hot_surface_c") cfg.fire_hot_surface_c = v;
        else if (key == "fire_oil_leak_dmg_thresh") cfg.fire_oil_leak_dmg_thresh = v;
        else if (key == "fire_fuel_leak_dmg_thresh") cfg.fire_fuel_leak_dmg_thresh = v;
        else if (key == "fire_risk_temp_rate") cfg.fire_risk_temp_rate = v;
        else if (key == "fire_risk_impact_thresh") cfg.fire_risk_impact_thresh = v;
        else if (key == "fire_risk_decay_rate") cfg.fire_risk_decay_rate = v;
        else if (key == "fire_engine_only_burnout_sec") cfg.fire_engine_only_burnout_sec = v;
        else if (key == "explosion_tank_dmg_thresh") cfg.explosion_tank_dmg_thresh = v;
        else if (key == "explosion_heat_rate_tank_zone") cfg.explosion_heat_rate_tank_zone = v;
        else if (key == "explosion_heat_rate_spread") cfg.explosion_heat_rate_spread = v;
        else if (key == "explosion_min_fuel") cfg.explosion_min_fuel = v;
    }
    s_thermal_cfg = cfg;
}

void Actor::InitEngineBayDamageZones()
{
    m_radiator_beams.clear();
    m_engine_beams.clear();
    m_fuel_tank_beams.clear();
    m_radiator_nodes.clear();
    m_engine_bay_nodes.clear();
    m_oil_sump_nodes.clear();
    m_fuel_tank_nodes.clear();
    ar_engine_damage = 0.0f;
    ar_radiator_damage = 0.0f;
    ar_fuel_tank_damage = 0.0f;
    ar_oil_level = 1.0f;
    ar_coolant_level = 1.0f;
    ar_fuel_level = 1.0f;
    ar_engine_temp_c = s_thermal_cfg.normal_temp_c;
    ar_residual_heat = 0.0f;
    ar_coolant_pressure = 0.0f;
    ar_coolant_leak_flow = 0.0f;
    ar_thermal_wear = 0.0f;
    ar_oil_seize_progress = 0.0f;
    ar_oil_pressure_low = false;
    ar_engine_seized = false;
    ar_seize_sound_pending = false;
    ar_fire_intensity = 0.0f;
    ar_fire_risk = 0.0f;
    ar_fuel_tank_heat = 0.0f;
    ar_fire_timer = 0.0f;
    ar_fire_burn_rem = 0.0f;
    ar_fire_zone = 0;
    ar_exploded = false;
    m_recent_impact_heat = 0.0f;
    m_prev_broken_for_fire = 0;
    m_prev_deformed_for_fire = 0;
    ar_explosion_events.clear();

    // Only combustion vehicles (cars 'c', trucks 't') have oil/coolant/fuel reservoirs; EVs & trailers skip cleanly.
    if (!ar_engine || ar_engine->isElectric() || ar_num_nodes < 8 ||
        ar_initial_node_positions.size() < static_cast<size_t>(ar_num_nodes))
        return;

    Vector3 fwd(-1.0f, 0.0f, 0.0f);
    if (ar_main_camera_node_pos >= 0 && ar_main_camera_node_pos < ar_num_nodes &&
        ar_main_camera_node_dir >= 0 && ar_main_camera_node_dir < ar_num_nodes)
    {
        Vector3 d = ar_initial_node_positions[ar_main_camera_node_pos] - ar_initial_node_positions[ar_main_camera_node_dir];
        if (d.squaredLength() > 1e-4f) fwd = d.normalisedCopy();
    }
    Vector3 up = Vector3::UNIT_Y;
    Vector3 right = fwd.crossProduct(up);
    if (right.squaredLength() < 1e-4f) right = Vector3::UNIT_Z;
    else right.normalise();
    up = right.crossProduct(fwd).normalisedCopy();

    float minF = 1e9f, maxF = -1e9f, minR = 1e9f, maxR = -1e9f, minU = 1e9f, maxU = -1e9f;
    for (int i = 0; i < ar_num_nodes; ++i)
    {
        if (ar_nodes[i].nd_tyre_node || ar_nodes[i].nd_rim_node || ar_nodes[i].nd_cinecam_node) continue;
        const Vector3& p = ar_initial_node_positions[i];
        float pf = p.dotProduct(fwd);
        float pr = p.dotProduct(right);
        float pu = p.dotProduct(up);
        minF = std::min(minF, pf); maxF = std::max(maxF, pf);
        minR = std::min(minR, pr); maxR = std::max(maxR, pr);
        minU = std::min(minU, pu); maxU = std::max(maxU, pu);
    }
    const float spanF = std::max(0.5f, maxF - minF);
    const float midR = 0.5f * (minR + maxR);
    const float halfW = std::max(0.35f, 0.5f * (maxR - minR));
    const float spanU = std::max(0.4f, maxU - minU);

    // 1. Inspect authentic RoR rig clues: soundsources (engine block node), props/flexbodies, nodes2 names!
    bool hasEngineAnchor = false;
    Vector3 engineAnchor = Vector3::ZERO;
    for (const auto& ss : ar_soundsources)
    {
        if (ss.node < 0 || ss.node >= ar_num_nodes) continue;
        std::string low = ss.scriptName;
        StringUtil::toLowerCase(low);
        if (low.find("engine") != std::string::npos || low.find("motor") != std::string::npos ||
            low.find("diesel") != std::string::npos || low.find("v8") != std::string::npos ||
            low.find("v6") != std::string::npos || low.find("i4") != std::string::npos)
        {
            engineAnchor = ar_initial_node_positions[ss.node];
            hasEngineAnchor = true;
            break;
        }
    }

    bool hasFuelAnchor = false;
    Vector3 fuelAnchor = Vector3::ZERO;
    auto checkNamedHint = [&](const std::string& name, NodeNum_t refNode) {
        if (refNode < 0 || refNode >= ar_num_nodes) return;
        std::string low = name;
        StringUtil::toLowerCase(low);
        if (!hasFuelAnchor &&
            (low.find("fuel") != std::string::npos || low.find("tank") != std::string::npos ||
             low.find("gas") != std::string::npos))
        {
            fuelAnchor = ar_initial_node_positions[refNode];
            hasFuelAnchor = true;
        }
        if (!hasEngineAnchor &&
            (low.find("engine") != std::string::npos || low.find("motor") != std::string::npos))
        {
            engineAnchor = ar_initial_node_positions[refNode];
            hasEngineAnchor = true;
        }
    };
    for (const auto& pd : ar_prop_defs) checkNamedHint(pd.meshName, pd.refNode);
    for (const auto& fd : ar_flexbody_defs) checkNamedHint(fd.meshName, fd.refNode);
    for (int i = 0; i < ar_num_nodes && i < static_cast<int>(ar_nodes_name.size()); ++i)
    {
        if (!ar_nodes_name[i].empty())
            checkNamedHint(ar_nodes_name[i], static_cast<NodeNum_t>(i));
    }

    // 2. Measure actual front & rear wheel axle positions from RoR wheels (for accurate fuel tank placement!)
    float rearAxleNF = 0.24f;
    float frontAxleNF = 0.78f;
    if (ar_num_wheels >= 2)
    {
        float minWhF = 1e9f, maxWhF = -1e9f;
        for (int wi = 0; wi < ar_num_wheels; ++wi)
        {
            const wheel_t& wh = ar_wheels[wi];
            if (!wh.wh_axis_node_0 || !wh.wh_axis_node_1) continue;
            Vector3 hp = 0.5f * (ar_initial_node_positions[wh.wh_axis_node_0->pos] +
                                 ar_initial_node_positions[wh.wh_axis_node_1->pos]);
            float nf = (hp.dotProduct(fwd) - minF) / spanF;
            minWhF = std::min(minWhF, nf);
            maxWhF = std::max(maxWhF, nf);
        }
        if (maxWhF > minWhF + 0.1f)
        {
            rearAxleNF = minWhF;
            frontAxleNF = maxWhF;
        }
    }
    const bool isTruck = (ar_engine->getEngineType() != 'c');

    std::vector<uint8_t> radMark(static_cast<size_t>(ar_num_nodes), 0);
    std::vector<uint8_t> oilMark(static_cast<size_t>(ar_num_nodes), 0);
    std::vector<uint8_t> fuelMark(static_cast<size_t>(ar_num_nodes), 0);

    for (int bi = 0; bi < ar_num_beams; ++bi)
    {
        const beam_t& b = ar_beams[bi];
        if (!b.p1 || !b.p2 || b.bm_type != BEAM_NORMAL || b.bounded != NOSHOCK || b.refL < 1e-4f) continue;
        if (b.p1->nd_tyre_node || b.p2->nd_tyre_node || b.p1->nd_rim_node || b.p2->nd_rim_node) continue;
        if (b.p1->nd_cinecam_node || b.p2->nd_cinecam_node) continue;

        const Vector3 mid = 0.5f * (ar_initial_node_positions[b.p1->pos] + ar_initial_node_positions[b.p2->pos]);
        const float nf = (mid.dotProduct(fwd) - minF) / spanF;
        const float nr = std::fabs(mid.dotProduct(right) - midR) / halfW;
        const float nu = (mid.dotProduct(up) - minU) / spanU;

        // A. Radiator core zone: recessed behind the outer bumper skin (nf 0.76..0.93, central 48% width, main chassis)
        if (nf >= 0.76f && nf <= 0.93f && nr <= 0.48f && b.detacher_group == DEFAULT_DETACHER_GROUP)
        {
            m_radiator_beams.push_back(bi);
            if (!radMark[b.p1->pos]) { radMark[b.p1->pos] = 1; m_engine_bay_nodes.push_back(b.p1->pos); m_radiator_nodes.push_back(b.p1->pos); }
            if (!radMark[b.p2->pos]) { radMark[b.p2->pos] = 1; m_engine_bay_nodes.push_back(b.p2->pos); m_radiator_nodes.push_back(b.p2->pos); }
        }

        // B. Engine block / oil sump zone: anchored to RoR engine sound node when available, else front bay
        bool inEngine = false;
        if (hasEngineAnchor)
        {
            inEngine = (mid.squaredDistance(engineAnchor) <= 0.85f * 0.85f) &&
                       (b.detacher_group == DEFAULT_DETACHER_GROUP);
        }
        else
        {
            inEngine = (nf >= 0.64f && nf <= 0.90f && nr <= 0.46f &&
                        b.detacher_group == DEFAULT_DETACHER_GROUP);
        }
        if (inEngine)
        {
            m_engine_beams.push_back(bi);
            if (nu <= 0.52f)
            {
                if (!oilMark[b.p1->pos]) { oilMark[b.p1->pos] = 1; m_oil_sump_nodes.push_back(b.p1->pos); }
                if (!oilMark[b.p2->pos]) { oilMark[b.p2->pos] = 1; m_oil_sump_nodes.push_back(b.p2->pos); }
            }
        }

        // C. Fuel tank zone:
        //    - Explicit RoR fuel/tank mesh/node name if present
        //    - Cars ('c'): rear underbody tank near/just ahead of rear axle
        //    - Trucks ('t'): low side-chassis saddle tanks between front and rear axles
        bool inFuel = false;
        if (hasFuelAnchor)
        {
            inFuel = (mid.squaredDistance(fuelAnchor) <= 0.80f * 0.80f);
        }
        else if (isTruck)
        {
            inFuel = (nf >= rearAxleNF + 0.08f && nf <= frontAxleNF - 0.10f &&
                      nr >= 0.22f && nr <= 0.95f && nu <= 0.46f);
        }
        else
        {
            inFuel = (nf >= std::max(0.08f, rearAxleNF - 0.10f) && nf <= std::min(0.55f, rearAxleNF + 0.16f) &&
                      nr <= 0.58f && nu <= 0.46f && b.detacher_group == DEFAULT_DETACHER_GROUP);
        }
        if (inFuel)
        {
            m_fuel_tank_beams.push_back(bi);
            if (!fuelMark[b.p1->pos]) { fuelMark[b.p1->pos] = 1; m_fuel_tank_nodes.push_back(b.p1->pos); }
            if (!fuelMark[b.p2->pos]) { fuelMark[b.p2->pos] = 1; m_fuel_tank_nodes.push_back(b.p2->pos); }
        }
    }

    // Fallbacks so every combustion rig has valid structural zones
    if (m_radiator_beams.size() < 4)
    {
        for (int bi = 0; bi < ar_num_beams; ++bi)
        {
            const beam_t& b = ar_beams[bi];
            if (!b.p1 || !b.p2 || b.bm_type != BEAM_NORMAL || b.bounded != NOSHOCK || b.refL < 1e-4f) continue;
            if (b.p1->nd_tyre_node || b.p2->nd_tyre_node || b.p1->nd_rim_node || b.p2->nd_rim_node) continue;
            if (b.p1->nd_cinecam_node || b.p2->nd_cinecam_node) continue;
            const Vector3 mid = 0.5f * (ar_initial_node_positions[b.p1->pos] + ar_initial_node_positions[b.p2->pos]);
            const float nf = (mid.dotProduct(fwd) - minF) / spanF;
            const float nr = std::fabs(mid.dotProduct(right) - midR) / halfW;
            if (nf >= 0.78f && nr <= 0.55f)
            {
                if (std::find(m_radiator_beams.begin(), m_radiator_beams.end(), bi) == m_radiator_beams.end())
                    m_radiator_beams.push_back(bi);
                if (!radMark[b.p1->pos]) { radMark[b.p1->pos] = 1; m_engine_bay_nodes.push_back(b.p1->pos); m_radiator_nodes.push_back(b.p1->pos); }
                if (!radMark[b.p2->pos]) { radMark[b.p2->pos] = 1; m_engine_bay_nodes.push_back(b.p2->pos); m_radiator_nodes.push_back(b.p2->pos); }
            }
        }
    }
    if (m_engine_beams.size() < 4)
        m_engine_beams = m_radiator_beams;
    if (m_oil_sump_nodes.empty())
        m_oil_sump_nodes = m_engine_bay_nodes;
    if (m_fuel_tank_beams.empty())
    {
        for (int bi = 0; bi < ar_num_beams; ++bi)
        {
            const beam_t& b = ar_beams[bi];
            if (!b.p1 || !b.p2 || b.bm_type != BEAM_NORMAL || b.bounded != NOSHOCK || b.refL < 1e-4f) continue;
            if (b.p1->nd_tyre_node || b.p2->nd_tyre_node || b.p1->nd_rim_node || b.p2->nd_rim_node) continue;
            const Vector3 mid = 0.5f * (ar_initial_node_positions[b.p1->pos] + ar_initial_node_positions[b.p2->pos]);
            const float nf = (mid.dotProduct(fwd) - minF) / spanF;
            if (nf <= 0.36f)
            {
                m_fuel_tank_beams.push_back(bi);
                if (!fuelMark[b.p1->pos]) { fuelMark[b.p1->pos] = 1; m_fuel_tank_nodes.push_back(b.p1->pos); }
            }
        }
    }
}

namespace {
static std::vector<int> BuildNodePanelGroups(const Actor& actor);
static bool IsPanelAttachment(const Actor& actor, const beam_t& beam, int firstGroup, int secondGroup);
}

void Actor::Ignite(uint8_t zone, float initialIntensity)
{
    if (!ar_fire_enabled || ar_exploded) return;
    if (!ar_engine || ar_engine->isElectric()) return;
    ar_fire_zone = (zone == 0) ? 2 : zone;
    ar_fire_intensity = std::max(ar_fire_intensity, Math::Clamp(initialIntensity, 0.15f, 1.0f));
}

void Actor::TriggerFuelExplosion()
{
    if (ar_exploded || !ar_nodes || !ar_beams || ar_num_nodes <= 0) return;
    ar_exploded = true;
    ar_fuel_level = 0.0f;
    ar_fire_zone = 3;
    ar_fire_intensity = 1.0f;
    ar_fire_burn_rem = 15.0f;
    ar_engine_seized = true;
    if (ar_engine)
    {
        ar_engine->setAcc(0.0f);
        ar_engine->setRPM(0.0f);
        ar_engine->setDamagePowerScale(0.0f);
        ar_engine->setEngineDestroyed(true);
    }
    for (int w = 0; w < ar_num_wheels; ++w)
    {
        ar_wheels[w].wh_is_detached = true;
        ar_wheels[w].wh_torque = 0.0f;
        ar_wheels[w].wh_speed = 0.0f;
        ar_wheels[w].wh_avg_speed = 0.0f;
        ar_wheels[w].wh_last_torque = 0.0f;
        ar_wheels[w].wh_last_retorque = 0.0f;
    }

    CalculateAveragePosition();
    const Vector3 blastOrigin = (!m_fuel_tank_nodes.empty())
        ? GetFuelTankPosition()
        : (m_avg_node_position - Vector3(0.0f, 0.25f, 0.0f));

    // Authentic soft-body fuel-tank detonation: rips open nearby panels (trunk/hood/doors)
    // and imparts a strong outward blast impulse while keeping the main chassis grounded!
    const std::vector<int> panelGroup = BuildNodePanelGroups(*this);
    for (int i = 0; i < ar_num_beams; ++i)
    {
        beam_t& b = ar_beams[i];
        if (b.bm_disabled || !b.p1 || !b.p2) continue;
        const int g1 = panelGroup[static_cast<size_t>(b.p1->pos)];
        const int g2 = panelGroup[static_cast<size_t>(b.p2->pos)];
        if (IsPanelAttachment(*this, b, g1, g2))
        {
            const Vector3 mid = (b.p1->AbsPosition + b.p2->AbsPosition) * 0.5f;
            if (mid.squaredDistance(blastOrigin) < 11.0f)
            {
                b.bm_broken = true;
                b.bm_disabled = true;
            }
        }
    }

    std::unordered_map<int, Vector3> groupCenters;
    std::unordered_map<int, int> groupCounts;
    for (int i = 0; i < ar_num_nodes; ++i)
    {
        int g = panelGroup[static_cast<size_t>(i)];
        groupCenters[g] += ar_nodes[i].AbsPosition;
        groupCounts[g] += 1;
        if (ar_nodes[i].nd_no_ground_contact && !ar_nodes[i].nd_cinecam_node &&
            (GetNumActiveConnectedBeams(i) == 0 || g != 1))
        {
            ar_nodes[i].nd_no_ground_contact = false;
        }
    }
    for (auto& kv : groupCenters)
        kv.second /= static_cast<float>(std::max(1, groupCounts[kv.first]));

    for (int i = 0; i < ar_num_nodes; ++i)
    {
        if (ar_nodes[i].nd_immovable) continue;
        ar_nodes[i].nd_damaged = true;
        int g = panelGroup[static_cast<size_t>(i)];
        const Vector3 delta = ar_nodes[i].AbsPosition - blastOrigin;
        const float dist = delta.length();
        const float falloff = Math::Clamp(1.0f - dist / 4.8f, 0.12f, 1.0f);
        if (g == 1)
        {
            // Main chassis jumps & shudders realistically without flying across the map
            const Vector3 dir = (dist > 0.05f) ? (delta / dist) : Vector3(0.0f, 1.0f, 0.0f);
            ar_nodes[i].Velocity += dir * (2.6f * falloff) + Vector3(0.0f, 3.8f * falloff, 0.0f);
            continue;
        }
        const Vector3 gDelta = groupCenters[g] - blastOrigin;
        const float gDist = gDelta.length();
        const Vector3 gDir = (gDist > 0.05f) ? (gDelta / gDist) : Vector3(0.0f, 1.0f, 0.0f);
        const bool isWheelGroup = (g >= 1000);
        const float baseSpeed = isWheelGroup
            ? Math::Clamp(6.8f / (gDist + 0.65f), 3.8f, 6.8f)
            : Math::Clamp(11.0f / (gDist + 0.65f), 5.0f, 11.5f);
        const Vector3 relPanel = ar_nodes[i].AbsPosition - groupCenters[g];
        Vector3 spinAxis = gDir.crossProduct(Vector3::UNIT_Y);
        if (spinAxis.squaredLength() < 0.01f) spinAxis = Vector3::UNIT_X;
        else spinAxis.normalise();
        if (isWheelGroup)
            ar_nodes[i].Velocity *= 0.25f;
        ar_nodes[i].Velocity += gDir * baseSpeed + Vector3(0.0f, isWheelGroup ? 2.8f : 4.4f, 0.0f) + spinAxis.crossProduct(relPanel) * (isWheelGroup ? 0.65f : 3.4f);
    }

    ar_explosion_events.push_back(ExplosionEvent{blastOrigin, 6.0f});
}

void Actor::UpdateEngineAndRadiatorDamage(float dtUpdate)
{
    // Strictly simulate on authoritative local actor only; remote MP peers receive state via "DM" trailer.
    if (ar_state != ActorState::LOCAL_SIMULATED) return;
    if (!ar_engine || ar_engine->isElectric() || ar_ongoing_reset) return;
    dtUpdate = Math::Clamp(dtUpdate, 0.0f, 0.1f);
    const EngineThermalConfig& cfg = s_thermal_cfg;

    // Measure actual structural damage in radiator, engine block, and fuel tank beam zones
    if (!m_radiator_beams.empty())
    {
        float radScore = 0.0f;
        int radHitBeams = 0;
        int radBroken = 0;
        for (int bi : m_radiator_beams)
        {
            const beam_t& b = ar_beams[bi];
            if (b.bm_broken)
            {
                radScore += 1.0f;
                radHitBeams++;
                radBroken++;
            }
            else if (b.refL > 1e-4f)
            {
                float strain = std::fabs(b.L - b.refL) / b.refL;
                if (strain > cfg.rad_beam_strain_thresh)
                {
                    radScore += std::min(1.0f, (strain - cfg.rad_beam_strain_thresh) * cfg.rad_beam_strain_scale);
                    radHitBeams++;
                }
            }
        }
        if (radHitBeams >= 2 || radBroken >= 1)
        {
            float rad = Math::Clamp((radScore / static_cast<float>(m_radiator_beams.size())) * 2.0f, 0.0f, 1.0f);
            if (rad > ar_radiator_damage)
                ar_radiator_damage = rad;
        }
    }

    if (!m_engine_beams.empty())
    {
        float engScore = 0.0f;
        for (int bi : m_engine_beams)
        {
            const beam_t& b = ar_beams[bi];
            if (b.bm_broken)
            {
                engScore += 1.0f;
            }
            else if (b.refL > 1e-4f)
            {
                float strain = std::fabs(b.L - b.refL) / b.refL;
                if (strain > 0.065f)
                    engScore += std::min(1.0f, (strain - 0.065f) * 4.5f);
            }
        }
        float eng = Math::Clamp((engScore / static_cast<float>(m_engine_beams.size())) * 2.4f, 0.0f, 1.0f);
        if (eng > ar_engine_damage)
            ar_engine_damage = eng;
    }

    if (!m_fuel_tank_beams.empty())
    {
        float fuelScore = 0.0f;
        for (int bi : m_fuel_tank_beams)
        {
            const beam_t& b = ar_beams[bi];
            if (b.bm_broken)
            {
                fuelScore += 1.0f;
            }
            else if (b.refL > 1e-4f)
            {
                float strain = std::fabs(b.L - b.refL) / b.refL;
                if (strain > 0.055f)
                    fuelScore += std::min(1.0f, (strain - 0.055f) * 4.8f);
            }
        }
        float fd = Math::Clamp((fuelScore / static_cast<float>(m_fuel_tank_beams.size())) * 2.5f, 0.0f, 1.0f);
        if (fd > ar_fuel_tank_damage)
            ar_fuel_tank_damage = fd;
    }

    const bool engRunning = ar_engine->isRunning();
    const bool isHeavyTruck = (ar_engine->getEngineType() == 't') || (ar_total_mass > 4800.0f);
    const float maxRpm = std::max(1500.0f, ar_engine->getShiftUpRPM());
    const float rpmFrac = engRunning ? Math::Clamp(ar_engine->getRPM() / maxRpm, 0.0f, isHeavyTruck ? 1.15f : 1.25f) : 0.0f;
    const float throttle = engRunning ? Math::Clamp(ar_engine->getAcc(), 0.0f, 1.0f) : 0.0f;
    const float speedMs = GetSpeedMs();

    // 1. Cooling circuit pressure (water pump RPM + thermal expansion + gradual residual decay on engine stop)
    const float radLeakSeverity = Math::Clamp(
        (ar_radiator_damage - cfg.rad_damage_leak_thresh) / std::max(0.05f, 1.0f - cfg.rad_damage_leak_thresh),
        0.0f, 1.0f);
    if (ar_coolant_level <= 0.001f)
    {
        ar_coolant_pressure = std::max(0.0f, ar_coolant_pressure - 2.5f * dtUpdate);
        ar_coolant_leak_flow = 0.0f;
    }
    else
    {
        const float thermalP = cfg.coolant_thermal_pressure_gain *
            Math::Clamp((ar_engine_temp_c - 84.0f) / 36.0f, 0.0f, 1.35f);
        const float pumpP = engRunning
            ? (cfg.coolant_pump_idle_pressure + cfg.coolant_pump_rpm_pressure * rpmFrac)
            : 0.0f;
        const float targetP = Math::Clamp((pumpP + thermalP) * (0.35f + 0.65f * ar_coolant_level), 0.0f, 1.5f);
        if (targetP > ar_coolant_pressure)
        {
            ar_coolant_pressure = std::min(targetP, ar_coolant_pressure + cfg.coolant_pressure_rise_rate * dtUpdate);
        }
        else
        {
            // Residual pressure bleeds off gradually after engine shutoff (faster when radiator puncture is large)
            const float bleedRate = cfg.coolant_pressure_decay_rate * (1.0f + radLeakSeverity * 1.45f);
            ar_coolant_pressure = std::max(targetP, ar_coolant_pressure - bleedRate * dtUpdate);
        }

        if (radLeakSeverity > 0.0f)
        {
            // Flow scales with actual radiator puncture severity AND current cooling circuit pressure
            // (gravity drip baseline 0.16 even at zero pressure, surging strongly with pump RPM & boil pressure)
            const float pressFactor = Math::Clamp(0.16f + ar_coolant_pressure * 0.72f, 0.16f, 1.25f);
            ar_coolant_leak_flow = Math::Clamp(radLeakSeverity * pressFactor, 0.0f, 1.0f);
            const float drainRate = cfg.coolant_leak_min_rate +
                (cfg.coolant_leak_max_rate - cfg.coolant_leak_min_rate) * ar_coolant_leak_flow;
            ar_coolant_level = std::max(0.0f, ar_coolant_level - drainRate * dtUpdate);
            if (ar_coolant_level <= 0.001f)
            {
                ar_coolant_level = 0.0f;
                ar_coolant_leak_flow = 0.0f;
            }
        }
        else
        {
            ar_coolant_leak_flow = 0.0f;
        }
    }

    // Oil & fuel reservoir leaks + normal driving fuel consumption
    if (ar_engine_damage > cfg.oil_damage_leak_thresh && ar_oil_level > 0.0f)
    {
        float t = Math::Clamp((ar_engine_damage - cfg.oil_damage_leak_thresh) / std::max(0.05f, 1.0f - cfg.oil_damage_leak_thresh), 0.0f, 1.0f);
        float rate = cfg.oil_leak_min_rate + (cfg.oil_leak_max_rate - cfg.oil_leak_min_rate) * t;
        ar_oil_level = std::max(0.0f, ar_oil_level - rate * dtUpdate);
    }
    if (ar_fuel_tank_damage > cfg.fuel_damage_leak_thresh && ar_fuel_level > 0.0f)
    {
        float t = Math::Clamp((ar_fuel_tank_damage - cfg.fuel_damage_leak_thresh) / std::max(0.05f, 1.0f - cfg.fuel_damage_leak_thresh), 0.0f, 1.0f);
        float rate = cfg.fuel_leak_min_rate + (cfg.fuel_leak_max_rate - cfg.fuel_leak_min_rate) * t;
        ar_fuel_level = std::max(0.0f, ar_fuel_level - rate * dtUpdate);
    }
    if (engRunning && ar_fuel_level > 0.0f)
    {
        // Semi trucks carry 600-1000L diesel tanks (~50 min highway cruise, ~23 min nonstop redline pulling)
        const float tankScale = isHeavyTruck ? 0.34f : 0.65f;
        float burnRate = (0.00014f + 0.00175f * rpmFrac * (0.25f + 0.75f * throttle)) * tankScale;
        ar_fuel_level = std::max(0.0f, ar_fuel_level - burnRate * dtUpdate);
    }

    // 2. Realistic Engine Thermodynamics (active combustion + residual heat soak + cooling efficiency)
    float heatIn = 0.0f;
    if (engRunning)
    {
        const float lowOilFactor = 1.0f - Math::Clamp(ar_oil_level / 0.45f, 0.0f, 1.0f);
        const float frictionMul = 1.0f + lowOilFactor * cfg.heat_low_oil_mult + ar_engine_damage * cfg.heat_eng_dmg_mult;
        // Dry/low coolant block heats noticeably faster because thermal mass of coolant is gone
        const float dryMassMul = 1.0f + (1.0f - Math::Clamp(ar_coolant_level, 0.0f, 1.0f)) * 0.42f;
        const float loadFrac = rpmFrac * (0.28f + 0.72f * throttle);
        // Heavy diesel trucks have massive cast-iron thermal inertia & lower peak heat-per-kg than high-revving gas cars
        const float truckHeatScale = isHeavyTruck ? 0.76f : 1.0f;
        heatIn = (cfg.heat_idle_c_per_s + cfg.heat_load_c_per_s * loadFrac + cfg.heat_rpm2_c_per_s * rpmFrac * rpmFrac)
            * frictionMul * dryMassMul * truckHeatScale;
        const float targetResidual = Math::Clamp(
            0.22f + loadFrac * 0.58f + Math::Clamp((ar_engine_temp_c - 85.0f) / 50.0f, 0.0f, 0.40f),
            0.0f, 1.0f);
        ar_residual_heat += (targetResidual - ar_residual_heat) * Math::Clamp(cfg.residual_heat_charge_rate * dtUpdate, 0.0f, 1.0f);
    }
    else if (ar_residual_heat > 0.001f)
    {
        // Engine OFF: active combustion stops, but hot iron/exhaust block releases residual heat soak gradually
        heatIn += ar_residual_heat * cfg.residual_heat_max_c_per_s;
        ar_residual_heat = std::max(0.0f, ar_residual_heat - cfg.residual_heat_release_rate * dtUpdate);
    }
    if (ar_fire_intensity > 0.01f)
        heatIn += cfg.heat_fire_c_per_s * ar_fire_intensity;

    const float radHealth = Math::Clamp(1.0f - ar_radiator_damage * 0.88f, 0.05f, 1.0f);
    const float coolEff = radHealth * Math::Clamp(ar_coolant_level * 1.12f, 0.0f, 1.0f);
    // Heavy trucks have high-CFM viscous cooling fans that pull strong airflow even during slow heavy towing
    const float fanBoost = (ar_engine_temp_c > 94.0f && engRunning)
        ? Math::Clamp((ar_engine_temp_c - 94.0f) / 10.0f, 0.0f, 1.0f) * (isHeavyTruck ? 0.52f : 0.24f)
        : 0.0f;
    const float baseAirflow = (isHeavyTruck ? std::max(cfg.airflow_base, 0.90f) : cfg.airflow_base) + fanBoost;
    const float airflow = baseAirflow + cfg.airflow_speed_gain * Math::Clamp(speedMs / cfg.airflow_ref_speed_ms, 0.0f, 1.35f);
    const float thermSpan = std::max(2.0f, cfg.thermostat_full_c - cfg.thermostat_open_c);
    const float thermostat = Math::Clamp((ar_engine_temp_c - cfg.thermostat_open_c) / thermSpan, 0.12f, 1.0f);
    const float pumpCirc = engRunning ? 1.0f : cfg.rad_cool_engine_off_factor;
    const float deltaAmb = std::max(0.0f, ar_engine_temp_c - cfg.ambient_temp_c);
    const float radCoeff = cfg.rad_cool_coeff * (isHeavyTruck ? 1.35f : 1.0f);
    const float radCool = deltaAmb * (radCoeff * coolEff * airflow * thermostat * pumpCirc);
    const float passiveCool = deltaAmb * (engRunning ? cfg.passive_cool_running : cfg.passive_cool_off);
    // Heavy truck blocks have higher thermal capacity so temperatures evolve smoothly instead of spiking
    const float thermalInertia = isHeavyTruck ? 0.70f : 1.0f;
    ar_engine_temp_c = Math::Clamp(ar_engine_temp_c + (heatIn - radCool - passiveCool) * thermalInertia * dtUpdate, cfg.ambient_temp_c, cfg.max_temp_c);

    // Boiling coolant evaporates when above boil_temp_c
    if (ar_engine_temp_c > cfg.boil_temp_c && ar_coolant_level > 0.0f)
    {
        float boilFrac = Math::Clamp((ar_engine_temp_c - cfg.boil_temp_c) / 26.0f, 0.0f, 1.0f);
        float boilRate = cfg.coolant_boil_rate * (0.35f + 0.95f * boilFrac);
        ar_coolant_level = std::max(0.0f, ar_coolant_level - boilRate * dtUpdate);
        if (ar_coolant_level <= 0.001f)
        {
            ar_coolant_level = 0.0f;
            ar_coolant_leak_flow = 0.0f;
        }
    }

    // Irreversible thermal damage accumulates on critical overheat (NEVER auto-heals when cooled!)
    if (engRunning && ar_engine_temp_c > cfg.overheat_wear_start_c)
    {
        const float overT = Math::Clamp((ar_engine_temp_c - cfg.overheat_wear_start_c) / 24.0f, 0.0f, 1.3f);
        const float rpmWearMul = 0.55f + cfg.thermal_wear_rpm_gain * rpmFrac;
        const float twRate = (cfg.thermal_wear_base_rate + cfg.thermal_wear_temp_gain * overT) * rpmWearMul;
        ar_thermal_wear = std::min(1.0f, ar_thermal_wear + twRate * dtUpdate);
    }

    // 3. Oil Pressure Warning, Progressive Power Loss & Irreversible Seizure
    ar_oil_pressure_low = (ar_oil_level < 0.28f) || (ar_engine_damage > 0.62f);
    if (engRunning && !ar_engine_seized && ar_oil_level < 0.16f)
    {
        float seizeRate = cfg.oil_seize_idle_rate + cfg.oil_seize_rpm2_rate * rpmFrac * rpmFrac;
        ar_oil_seize_progress = std::min(1.0f, ar_oil_seize_progress + seizeRate * dtUpdate);
    }

    const bool fuelEmpty = (ar_fuel_level <= 0.001f);
    const bool nowSeized = ar_engine_seized || (ar_engine_damage >= 0.78f) ||
                           (ar_oil_seize_progress >= 1.0f) || (ar_thermal_wear >= 1.0f);
    if (nowSeized)
    {
        if (!ar_engine_seized)
        {
            ar_engine_seized = true;
            ar_seize_sound_pending = true;
        }
        ar_engine->setDamagePowerScale(0.0f);
        ar_engine->setEngineDestroyed(true);
    }
    else if (fuelEmpty)
    {
        ar_engine->setDamagePowerScale(0.0f);
        ar_engine->setEngineDestroyed(true);
    }
    else
    {
        float powerMul = 1.0f;
        if (ar_engine_damage > 0.25f)
        {
            float t = Math::Clamp((ar_engine_damage - 0.25f) / 0.53f, 0.0f, 1.0f);
            powerMul *= (1.0f - 0.55f * t);
        }
        if (ar_oil_level < 0.22f)
        {
            powerMul *= (0.55f + 0.45f * (ar_oil_level / 0.22f));
        }
        if (ar_oil_seize_progress > 0.18f)
        {
            powerMul *= (1.0f - 0.45f * ar_oil_seize_progress);
        }
        // Gradual power degradation from live critical overheat temperature
        if (ar_engine_temp_c > cfg.overheat_power_start_c)
        {
            float ht = Math::Clamp((ar_engine_temp_c - cfg.overheat_power_start_c) / 26.0f, 0.0f, 1.0f);
            powerMul *= (1.0f - cfg.overheat_power_drop_max * ht);
        }
        // Permanent power degradation from accumulated irreversible thermal wear (persists even after cooling!)
        if (ar_thermal_wear > 0.05f)
        {
            powerMul *= (1.0f - cfg.thermal_wear_power_drop_max * ar_thermal_wear);
        }
        ar_engine->setDamagePowerScale(Math::Clamp(powerMul, 0.12f, 1.0f));
    }

    // 4. Realistic Vehicle Fire Ignition (requires combustible leak + ignition source; NEVER bare overheat!)
    //    and Optional Fuel Tank Explosion (engine-only fires with intact tank burn out without exploding!)
    const int curBroken = GetBrokenBeamCount();
    const int curDeformed = GetDeformedBeamCount();
    const int dBroken = std::max(0, curBroken - m_prev_broken_for_fire);
    const int dDeformed = std::max(0, curDeformed - m_prev_deformed_for_fire);
    m_prev_broken_for_fire = curBroken;
    m_prev_deformed_for_fire = curDeformed;

    m_recent_impact_heat = std::max(0.0f, m_recent_impact_heat - dtUpdate * 0.45f);
    if (dBroken > 0 || dDeformed > 0)
        m_recent_impact_heat = std::min(2.5f, m_recent_impact_heat + dBroken * 0.055f + dDeformed * 0.008f);
    if (!ar_spark_events.empty())
        m_recent_impact_heat = std::min(2.5f, m_recent_impact_heat + 0.18f);
    const bool rolledOver = (GetUp().y < 0.12f);
    if (rolledOver && (ar_fuel_tank_damage > cfg.fire_fuel_leak_dmg_thresh || ar_engine_damage > 0.40f))
        m_recent_impact_heat = std::min(2.5f, m_recent_impact_heat + 0.35f * dtUpdate);

    const bool hasFuelLeak = (ar_fuel_tank_damage > cfg.fire_fuel_leak_dmg_thresh && ar_fuel_level > cfg.explosion_min_fuel);
    const bool hasOilLeak = (ar_engine_damage > cfg.fire_oil_leak_dmg_thresh && ar_oil_level > 0.04f);

    if (ar_fire_enabled && !ar_exploded)
    {
        if (ar_fire_intensity <= 0.001f)
        {
            if (hasFuelLeak && m_recent_impact_heat > cfg.fire_risk_impact_thresh)
            {
                Ignite(2, 0.34f);
            }
            else if (hasOilLeak && ar_engine_damage > 0.50f && m_recent_impact_heat > (cfg.fire_risk_impact_thresh + 0.08f))
            {
                Ignite(1, 0.28f);
            }
            else if (dBroken >= 24 && hasFuelLeak && (ar_fuel_tank_damage > 0.28f || ar_engine_damage > 0.45f))
            {
                // Extreme high-speed smash with ruptured fuel tank: intense blaze
                Ignite(3, 0.72f);
                ar_fuel_tank_heat = 0.52f;
            }
            else if (ar_engine_temp_c >= cfg.fire_hot_surface_c && (hasOilLeak || hasFuelLeak))
            {
                // Hot exhaust/block ignites leaking combustible oil or fuel progressively (NEVER bare coolant overheat!)
                const float tempExcess = Math::Clamp((ar_engine_temp_c - cfg.fire_hot_surface_c) / 18.0f, 0.25f, 1.5f);
                const float leakFactor = hasFuelLeak ? 1.35f : Math::Clamp((ar_engine_damage - cfg.fire_oil_leak_dmg_thresh) * 1.8f, 0.35f, 1.15f);
                ar_fire_risk = std::min(1.0f, ar_fire_risk + cfg.fire_risk_temp_rate * tempExcess * leakFactor * dtUpdate);
                if (ar_fire_risk >= 1.0f)
                {
                    Ignite(hasFuelLeak ? 2 : 1, 0.26f);
                    ar_fire_risk = 0.0f;
                }
            }
            else
            {
                ar_fire_risk = std::max(0.0f, ar_fire_risk - cfg.fire_risk_decay_rate * dtUpdate);
            }
        }
        else
        {
            ar_fire_timer += dtUpdate;
            if (ar_fire_timer > 1.8f && !ar_engine_seized)
            {
                ar_engine_seized = true;
                ar_engine->setDamagePowerScale(0.0f);
                ar_engine->setEngineDestroyed(true);
            }

            // Can this fire reach / detonate the fuel tank?
            // Tank detonates ONLY if tank zone is burning OR tank is damaged/leaking AND has fuel!
            const bool tankAtRisk = (ar_fuel_level > cfg.explosion_min_fuel) &&
                (ar_fire_zone == 2 || ar_fire_zone == 3 || ar_fuel_tank_damage >= cfg.explosion_tank_dmg_thresh);

            if (tankAtRisk)
            {
                ar_fire_intensity = std::min(1.0f, ar_fire_intensity + 0.22f * dtUpdate);
                if (ar_fire_timer > 2.4f && ar_fuel_tank_damage >= cfg.explosion_tank_dmg_thresh)
                    ar_fire_zone = 3;
                const float heatRate = (ar_fire_zone == 2 || ar_fire_zone == 3)
                    ? cfg.explosion_heat_rate_tank_zone
                    : cfg.explosion_heat_rate_spread;
                ar_fuel_tank_heat += heatRate * (0.75f + 0.50f * ar_fire_intensity) * dtUpdate;
                if (ar_fuel_tank_heat >= 1.0f)
                {
                    TriggerFuelExplosion();
                }
            }
            else
            {
                // Engine-only fire with intact fuel tank (or empty tank): burns & destroys engine, then burns out WITHOUT exploding!
                if (ar_fire_timer < cfg.fire_engine_only_burnout_sec * 0.65f)
                {
                    ar_fire_intensity = std::min(0.85f, ar_fire_intensity + 0.20f * dtUpdate);
                }
                else
                {
                    ar_fire_intensity = std::max(0.0f, ar_fire_intensity - 0.16f * dtUpdate);
                    if (ar_fire_intensity <= 0.005f)
                    {
                        ar_fire_intensity = 0.0f;
                        ar_fire_zone = 0;
                        ar_fire_timer = 0.0f;
                    }
                }
            }
        }
    }
    else if (ar_exploded && ar_fire_burn_rem > 0.0f)
    {
        ar_fire_burn_rem = std::max(0.0f, ar_fire_burn_rem - dtUpdate);
        ar_fire_intensity = Math::Clamp(ar_fire_burn_rem / 6.0f, 0.0f, 0.85f);
        if (ar_fire_burn_rem <= 0.001f)
        {
            ar_fire_intensity = 0.0f;
            ar_fire_zone = 0;
        }
    }
}

static Vector3 AverageIntactNodes(const Actor& actor, const std::vector<NodeNum_t>& list, const Vector3& fallback, float yBias)
{
    if (!actor.ar_nodes || actor.ar_num_nodes <= 0) return fallback;
    const Vector3 anchor = (actor.ar_main_camera_node_pos >= 0 && actor.ar_main_camera_node_pos < actor.ar_num_nodes)
        ? actor.ar_nodes[actor.ar_main_camera_node_pos].AbsPosition
        : actor.GetPosition();
    Vector3 sum = Vector3::ZERO;
    int cnt = 0;
    for (NodeNum_t nid : list)
    {
        if (nid < 0 || nid >= actor.ar_num_nodes) continue;
        if (actor.ar_nodes[nid].AbsPosition.squaredDistance(anchor) > 16.0f) continue;
        sum += actor.ar_nodes[nid].AbsPosition;
        cnt++;
    }
    if (cnt > 0)
        return sum / static_cast<float>(cnt) + Vector3(0.0f, yBias, 0.0f);
    return fallback;
}

Vector3 Actor::GetEngineBayPosition() const
{
    Vector3 fb = m_avg_node_position + GetDirection().normalisedCopy() * 1.4f + Vector3(0.0f, 0.35f, 0.0f);
    return AverageIntactNodes(*this, m_engine_bay_nodes, fb, 0.18f);
}

Vector3 Actor::GetOilSumpPosition() const
{
    Vector3 fb = m_avg_node_position + GetDirection().normalisedCopy() * 1.15f + Vector3(0.0f, -0.15f, 0.0f);
    return AverageIntactNodes(*this, m_oil_sump_nodes, fb, -0.08f);
}

Vector3 Actor::GetFuelTankPosition() const
{
    Vector3 fb = m_avg_node_position - GetDirection().normalisedCopy() * 1.25f + Vector3(0.0f, -0.15f, 0.0f);
    return AverageIntactNodes(*this, m_fuel_tank_nodes, fb, -0.06f);
}

void Actor::GetRadiatorLeakSource(Vector3& outPos, Vector3& outDir) const
{
    Vector3 fwd = GetDirection();
    if (fwd.squaredLength() < 1e-4f) fwd = Vector3(-1.0f, 0.0f, 0.0f);
    else fwd.normalise();
    Vector3 up = GetUp();
    if (up.squaredLength() < 1e-4f) up = Vector3::UNIT_Y;
    else up.normalise();

    // Ejection direction follows live deformed front radiator face: angled forward & downward
    outDir = (fwd * 0.58f - up * 0.81f);
    if (outDir.squaredLength() > 1e-4f) outDir.normalise();
    else outDir = Vector3(0.0f, -1.0f, 0.0f);

    const Vector3 fallback = m_avg_node_position + fwd * 1.45f - up * 0.12f;
    if (!ar_nodes || ar_num_nodes <= 0)
    {
        outPos = fallback;
        return;
    }

    const Vector3 anchor = (ar_main_camera_node_pos >= 0 && ar_main_camera_node_pos < ar_num_nodes)
        ? ar_nodes[ar_main_camera_node_pos].AbsPosition
        : GetPosition();

    // Prefer the ACTUAL damaged/deformed radiator beams so the leak follows crumpled radiator geometry!
    Vector3 wSum = Vector3::ZERO;
    float wTotal = 0.0f;
    if (ar_beams && !m_radiator_beams.empty())
    {
        const float thresh = s_thermal_cfg.rad_beam_strain_thresh;
        const float scale = s_thermal_cfg.rad_beam_strain_scale;
        for (int bi : m_radiator_beams)
        {
            if (bi < 0 || bi >= ar_num_beams) continue;
            const beam_t& b = ar_beams[bi];
            if (!b.p1 || !b.p2) continue;
            float w = 0.0f;
            if (b.bm_broken)
            {
                w = 1.0f;
            }
            else if (b.refL > 1e-4f)
            {
                float strain = std::fabs(b.L - b.refL) / b.refL;
                if (strain > thresh)
                    w = Math::Clamp((strain - thresh) * scale, 0.0f, 1.0f);
            }
            if (w <= 0.02f) continue;
            Vector3 mid = 0.5f * (b.p1->AbsPosition + b.p2->AbsPosition);
            if (mid.squaredDistance(anchor) > 16.0f) continue;
            wSum += mid * w;
            wTotal += w;
        }
    }

    if (wTotal > 0.01f)
    {
        outPos = (wSum / wTotal) - up * 0.08f;
        return;
    }

    // Fallback to live deformed radiator zone nodes (remote MP peers or uniform radiator damage)
    const std::vector<NodeNum_t>& list = !m_radiator_nodes.empty() ? m_radiator_nodes : m_engine_bay_nodes;
    outPos = AverageIntactNodes(*this, list, fallback, -0.06f);
}

Vector3 Actor::ComputeSpawnPosForTarget(const Vector3& targetGroundPos, const Quaternion& targetRot) const
{
    if (ar_num_nodes <= 0 || ar_initial_node_positions.empty())
        return targetGroundPos + Vector3(0.0f, 0.5f, 0.0f);

    Vector3 rotSum = Vector3::ZERO;
    float rotMinY = std::numeric_limits<float>::max();
    const int n = std::min(ar_num_nodes, static_cast<int>(ar_initial_node_positions.size()));
    for (int i = 0; i < n; ++i)
    {
        Vector3 rp = targetRot * ar_initial_node_positions[i];
        rotSum += rp;
        if (rp.y < rotMinY) rotMinY = rp.y;
    }
    Vector3 rotCenter = rotSum / static_cast<float>(n);
    return Vector3(
        targetGroundPos.x - rotCenter.x,
        targetGroundPos.y + 0.08f - rotMinY,
        targetGroundPos.z - rotCenter.z);
}

void Actor::TranslateAndRotateInPlace(const Vector3& deltaPos, float deltaYawRad, bool levelUpright)
{
    if (ar_num_nodes <= 0 || !ar_nodes)
        return;

    CalculateAveragePosition();
    const Vector3 center = m_avg_node_position;

    Quaternion rot = Quaternion::IDENTITY;
    if (levelUpright)
    {
        Vector3 curFwd = GetDirection();
        if (curFwd.squaredLength() < 1e-4f) curFwd = Vector3(-1.0f, 0.0f, 0.0f);
        else curFwd.normalise();
        Vector3 curUp = GetUp();
        if (curUp.squaredLength() < 1e-4f) curUp = Vector3::UNIT_Y;
        else curUp.normalise();

        // Shortest-arc quaternion aligning current Up -> world +Y (flips upside-down cars cleanly!)
        Vector3 tiltAxis = curUp.crossProduct(Vector3::UNIT_Y);
        float cosAng = Math::Clamp(curUp.dotProduct(Vector3::UNIT_Y), -1.0f, 1.0f);
        if (tiltAxis.squaredLength() > 1e-6f)
        {
            tiltAxis.normalise();
            rot = Quaternion(Radian(std::acos(cosAng)), tiltAxis);
        }
        else if (cosAng < -0.5f)
        {
            Vector3 rollAxis(curFwd.x, 0.0f, curFwd.z);
            if (rollAxis.squaredLength() < 1e-4f) rollAxis = Vector3::UNIT_X;
            else rollAxis.normalise();
            rot = Quaternion(Radian(3.14159265f), rollAxis);
        }
        rot.normalise();
    }
    if (std::fabs(deltaYawRad) > 1e-6f)
    {
        rot = Quaternion(Radian(deltaYawRad), Vector3::UNIT_Y) * rot;
        rot.normalise();
    }

    const Vector3 newCenter = center + deltaPos;
    for (int i = 0; i < ar_num_nodes; ++i)
    {
        ar_nodes[i].AbsPosition = newCenter + rot * (ar_nodes[i].AbsPosition - center);
        ar_nodes[i].Velocity = Vector3::ZERO;
        ar_nodes[i].Forces = Vector3::ZERO;
        ar_nodes[i].nd_has_ground_contact = false;
        ar_nodes[i].nd_has_mesh_contact = false;
    }
    ar_origin = ar_nodes[0].AbsPosition;
    for (int i = 0; i < ar_num_nodes; ++i)
        ar_nodes[i].RelPosition = ar_nodes[i].AbsPosition - ar_origin;

    for (int i = 0; i < ar_num_wheels; ++i)
    {
        ar_wheels[i].wh_speed = 0.0f;
        ar_wheels[i].wh_avg_speed = 0.0f;
        ar_wheels[i].wh_torque = 0.0f;
        ar_wheels[i].wh_last_torque = 0.0f;
        ar_wheels[i].wh_last_retorque = 0.0f;
    }
    ar_wheel_speed = 0.0f;
    ar_wheel_spin = 0.0f;
    ar_avg_wheel_speed = 0.0f;

    CalculateAveragePosition();
    UpdateBoundingBoxes();
    m_rigid_dirty = true;
    m_lite.dirty = true;
    for (auto& wv : ar_wheel_visuals) wv.UpdateTire(*this);
}

void Actor::TeleportTo(const Vector3& targetGroundPos, float targetYawRad, bool resetDamage)
{
    if (ar_num_nodes <= 0 || !ar_nodes)
        return;

    if (resetDamage)
    {
        const Vector3 savedPos = m_spawn_position;
        const Quaternion savedRot = m_spawn_rotation;
        Quaternion q(Radian(targetYawRad), Vector3::UNIT_Y);
        Vector3 sp = ComputeSpawnPosForTarget(targetGroundPos, q);
        ResetPosition(sp, q);
        // Preserve the actor's saved respawn point so Teleport doesn't overwrite Set Spawn Point!
        m_spawn_position = savedPos;
        m_spawn_rotation = savedRot;
        return;
    }

    // Preserve current deformation while uprighting & placing lowest node cleanly 8cm above targetGroundPos
    Vector3 curFwd = GetDirection();
    float curYaw = std::atan2(curFwd.z, -curFwd.x);
    float deltaYaw = targetYawRad - curYaw;
    TranslateAndRotateInPlace(Vector3::ZERO, deltaYaw, true);

    float minY = ar_nodes[0].AbsPosition.y;
    Vector3 geomCenter = Vector3::ZERO;
    for (int i = 0; i < ar_num_nodes; ++i)
    {
        geomCenter += ar_nodes[i].AbsPosition;
        if (ar_nodes[i].AbsPosition.y < minY) minY = ar_nodes[i].AbsPosition.y;
    }
    geomCenter /= static_cast<float>(ar_num_nodes);

    Vector3 delta(
        targetGroundPos.x - geomCenter.x,
        (targetGroundPos.y + 0.08f) - minY,
        targetGroundPos.z - geomCenter.z);
    TranslateAndRotateInPlace(delta, 0.0f, false);
}

void Actor::LoadFlexBodyMeshes(const std::unordered_map<std::string, std::vector<uint8_t>>& meshBuffers)
{
    ar_loaded_meshes.clear();
    ar_loaded_submeshes.clear();
    ar_flexbodies.clear();
    ar_wheel_visuals.clear();
    m_lite.partsBuilt = false;
    m_lite.parts.clear();

    for (const auto& kv : meshBuffers)
    {
        std::vector<RawMeshData> subs;
        if (ParseRorMeshMulti(kv.second.data(), kv.second.size(), subs) && !subs.empty())
        {
            ar_loaded_meshes[kv.first] = subs[0];
            ar_loaded_submeshes[kv.first] = std::move(subs);
        }
    }

    std::vector<int> tyreNodeToWheel(static_cast<size_t>(std::max(0, ar_num_nodes)), -1);
    for (int wi = 0; wi < ar_num_wheels; ++wi)
    {
        const wheel_t& wh = ar_wheels[wi];
        for (int k = 0; k < wh.wh_num_nodes; ++k)
            if (wh.wh_nodes[k] && wh.wh_nodes[k]->pos >= 0 && wh.wh_nodes[k]->pos < ar_num_nodes)
                tyreNodeToWheel[static_cast<size_t>(wh.wh_nodes[k]->pos)] = wi;
    }

    for (const auto& def : ar_flexbody_defs)
    {
        auto it = ar_loaded_submeshes.find(def.meshName);
        if (it == ar_loaded_submeshes.end()) continue;
        for (const auto& sub : it->second)
        {
            FlexBodyInstance inst;
            if (inst.Init(*this, def, sub))
            {
                // Auto-detect tyre FlexBodies (works universally for flexbodywheels & manual flextires like mv4tireF.mesh!)
                const auto& used = inst.GetUsedNodes();
                if (!used.empty() && ar_num_wheels > 0)
                {
                    std::vector<int> counts(static_cast<size_t>(ar_num_wheels), 0);
                    int bestW = -1, bestCnt = 0;
                    for (NodeNum_t nid : used)
                    {
                        if (nid >= 0 && nid < ar_num_nodes && ar_nodes[nid].nd_tyre_node)
                        {
                            int w = tyreNodeToWheel[static_cast<size_t>(nid)];
                            if (w >= 0 && ++counts[static_cast<size_t>(w)] > bestCnt)
                            {
                                bestCnt = counts[static_cast<size_t>(w)];
                                bestW = w;
                            }
                        }
                    }
                    if (bestW >= 0 && bestCnt * 2 >= static_cast<int>(used.size()))
                        inst.SetWheelIndex(bestW);
                }
                ar_flexbodies.push_back(std::move(inst));
            }
        }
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
    if (m_lite.active && ar_state == ActorState::LOCAL_SIMULATED)
    {
        UpdateLiteFlexBodies(1.0f / 60.0f);
        return;
    }
    // Remote networked actors use float16 relative node compression (~2-4mm quantization):
    // 4.0mm threshold ensures even subtle crash deformation appears promptly on remote vehicles
    // while avoiding idle per-frame reskinning now that remote nodes interpolate cleanly in [0, 1].
    const float deformThresh = (ar_state == ActorState::NETWORKED_OK)
        ? 0.0040f
        : (ar_simplified_physics ? 0.006f : 0.0025f);
    int reskinned = 0;
    for (auto& fb : ar_flexbodies)
    {
        if (fb.ComputeAdaptive(*this, deformThresh))
            ++reskinned;
    }
    if (!m_pending_scrapes.empty())
    {
        for (auto& fb : ar_flexbodies)
        {
            if (fb.ApplyLocalizedScrapes(*this, m_pending_scrapes))
                ++reskinned;
        }
        m_pending_scrapes.clear();
    }
    m_last_flex_reskin_count = reskinned;
    if (m_panel_open_mask != 0)
        StepPanelHingesAndApply(1.0f / 60.0f);
    else
    {
        // Finish smooth closing swing even after mask returns to 0
        bool anyOpen = false;
        for (const auto& ps : m_lite.parts)
            if (!ps.detached && ps.openAngle > 0.004f) { anyOpen = true; break; }
        if (anyOpen)
            StepPanelHingesAndApply(1.0f / 60.0f);
    }
    for (auto& wv : ar_wheel_visuals)
        wv.UpdateTire(*this);
}

void Actor::SetThrottle(float throttle)
{
    m_user_throttle = Math::Clamp(throttle, 0.0f, 1.0f);
    if (ar_engine && !ar_cc_enabled)
        ar_engine->autoSetAcc(m_user_throttle);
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
        if (ar_engine->getAutoMode() == SimGearboxMode::AUTO)
            ar_engine->autoShiftSet(Engine::REAR);
        else
            ar_engine->setGear(-1);
    }
    else
    {
        if (ar_engine->getAutoMode() == SimGearboxMode::AUTO)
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

float Actor::ComputeCommandPairProgress(const CommandPairInfo& cp) const
{
    if (cp.isRotator && cp.rotatorIndex >= 0 && cp.rotatorIndex < ar_num_rotators)
    {
        float deg = std::fmod(ar_rotators[cp.rotatorIndex].angle * (180.0f / Math::PI), 360.0f);
        if (deg < 0.0f) deg += 360.0f;
        return deg / 360.0f;
    }
    float avgProgress = 0.0f;
    int validCount = 0;
    if (!cp.beamRefs.empty())
    {
        for (const auto& br : cp.beamRefs)
        {
            if (br.beamIdx < 0 || br.beamIdx >= ar_num_beams || ar_beams[br.beamIdx].refL <= 1e-5f)
                continue;
            const float clen = ar_beams[br.beamIdx].L / ar_beams[br.beamIdx].refL;
            const float span = std::max(1e-4f, br.longBound - br.shortBound);
            float p = Math::Clamp((clen - br.shortBound) / span, 0.0f, 1.0f);
            // Align inverted beams (reversed key pair) and contraction-from-rest pairs (0% at spawn, 100% open!)
            if (br.swapped) p = 1.0f - p;
            if (cp.contractFromRest) p = 1.0f - p;
            avgProgress += p;
            validCount++;
        }
    }
    else
    {
        const float span = std::max(1e-4f, cp.longBound - cp.shortBound);
        for (int bi : cp.beamIndices)
        {
            if (bi >= 0 && bi < ar_num_beams && ar_beams[bi].refL > 1e-5f)
            {
                float clen = ar_beams[bi].L / ar_beams[bi].refL;
                float p = Math::Clamp((clen - cp.shortBound) / span, 0.0f, 1.0f);
                if (cp.contractFromRest) p = 1.0f - p;
                avgProgress += p;
                validCount++;
            }
        }
    }
    return (validCount > 0) ? (avgProgress / static_cast<float>(validCount)) : 0.0f;
}

int Actor::GetCommandPairMovingDir(const CommandPairInfo& cp) const
{
    if (cp.isRotator)
    {
        if (cp.longKey >= 1 && cp.longKey <= MAX_COMMANDS && const_cast<Actor*>(this)->ar_command_key[cp.longKey].commandValue > 0.1f)
            return 1;
        if (cp.shortKey >= 1 && cp.shortKey <= MAX_COMMANDS && const_cast<Actor*>(this)->ar_command_key[cp.shortKey].commandValue > 0.1f)
            return -1;
        return 0;
    }
    const int openKey = cp.contractFromRest ? cp.shortKey : cp.longKey;
    if (openKey < 1 || openKey > MAX_COMMANDS) return 0;
    const auto& ck = const_cast<Actor*>(this)->ar_command_key[openKey];
    for (const auto& cb : ck.beams)
    {
        if (cb.cmb_state && cb.cmb_state->auto_moving_mode != 0)
        {
            const int openDir = cb.cmb_is_contraction ? -1 : 1;
            return (openDir * cb.cmb_state->auto_moving_mode > 0) ? 1 : -1;
        }
    }
    return 0;
}

void Actor::ToggleCommandPair(int shortKey, int longKey)
{
    if (shortKey < 1 || shortKey > MAX_COMMANDS || longKey < 1 || longKey > MAX_COMMANDS)
        return;

    const CommandPairInfo* found = nullptr;
    for (const auto& cp : ar_command_pairs)
    {
        if ((cp.shortKey == shortKey && cp.longKey == longKey) ||
            (cp.shortKey == longKey && cp.longKey == shortKey))
        {
            found = &cp;
            break;
        }
    }

    float avgProgress = found ? ComputeCommandPairProgress(*found) : 0.0f;
    int movingDir = found ? GetCommandPairMovingDir(*found) : 0;
    const bool contractFromRest = found ? found->contractFromRest : false;
    const int openKey = contractFromRest ? shortKey : longKey;
    const int closeKey = contractFromRest ? longKey : shortKey;

    const bool shouldClose = (movingDir > 0) || (movingDir == 0 && avgProgress > 0.5f);
    const int activeKey = shouldClose ? closeKey : openKey;

    // Activate EVERY beam bound to activeKey in its own authentic RoR direction (handles counter-acting beams!)
    for (auto& cb : ar_command_key[activeKey].beams)
    {
        if (cb.cmb_state)
            cb.cmb_state->auto_moving_mode = static_cast<int8_t>(cb.cmb_is_contraction ? -2 : 2);
    }
}

namespace {

// Generically assign each node a panel group ID derived purely from flexbody forsets (zero hardcode).
// Nodes belonging to the same flexbody panel share a group ID so breaking inter-panel beams detaches
// doors, hood, bumpers, tailgate, and wheels cleanly without tearing FlexBody triangles into stretched strips!
static std::vector<int> BuildNodePanelGroups(const Actor& actor)
{
    // Zero distinguishes unassigned nodes from explicit members of the chassis forset.
    std::vector<int> group(static_cast<size_t>(actor.ar_num_nodes), 0);
    // Assign smaller/more-specific forsets later so sub-panels (doors, hood, bumpers, tailgate)
    // override the main chassis group if they ever overlap.
    std::vector<size_t> order(actor.ar_flexbody_defs.size());
    for (size_t i = 0; i < order.size(); ++i) order[i] = i;
    std::sort(order.begin(), order.end(), [&](size_t a, size_t b) {
        return actor.ar_flexbody_defs[a].forsetNodes.size() > actor.ar_flexbody_defs[b].forsetNodes.size();
    });

    int nextGroup = 1;
    std::unordered_map<size_t, int> sigToGroup;
    for (size_t idx : order)
    {
        const auto& fsn = actor.ar_flexbody_defs[idx].forsetNodes;
        if (fsn.empty()) continue;
        size_t sig = fsn.size() * 1315423911u;
        for (NodeNum_t nid : fsn) sig ^= static_cast<size_t>(nid) + 0x9e3779b9u + (sig << 6) + (sig >> 2);
        int gid = 0;
        auto it = sigToGroup.find(sig);
        if (it != sigToGroup.end()) gid = it->second;
        else { gid = nextGroup++; sigToGroup[sig] = gid; }
        for (NodeNum_t nid : fsn)
        {
            if (nid >= 0 && nid < actor.ar_num_nodes && !actor.ar_nodes[nid].nd_cinecam_node)
                group[static_cast<size_t>(nid)] = gid;
        }
    }
    // Give each wheel assembly (outer tire nodes + both hub axis nodes) its own distinct group ID
    // so the entire wheel + rim + tire detaches cleanly as one intact unit with ZERO tire stretching!
    for (int w = 0; w < actor.ar_num_wheels; ++w)
    {
        int wgid = 1000 + w;
        const wheel_t& wh = actor.ar_wheels[w];
        for (int j = 0; j < wh.wh_num_nodes; ++j)
        {
            if (wh.wh_nodes[j] && wh.wh_nodes[j]->pos >= 0 && wh.wh_nodes[j]->pos < actor.ar_num_nodes)
                group[static_cast<size_t>(wh.wh_nodes[j]->pos)] = wgid;
        }
        for (int j = 0; j < wh.wh_num_rim_nodes; ++j)
        {
            if (wh.wh_rim_nodes[j] && wh.wh_rim_nodes[j]->pos >= 0 && wh.wh_rim_nodes[j]->pos < actor.ar_num_nodes)
                group[static_cast<size_t>(wh.wh_rim_nodes[j]->pos)] = wgid;
        }
        if (wh.wh_axis_node_0 && wh.wh_axis_node_0->pos >= 0 && wh.wh_axis_node_0->pos < actor.ar_num_nodes)
            group[static_cast<size_t>(wh.wh_axis_node_0->pos)] = wgid;
        if (wh.wh_axis_node_1 && wh.wh_axis_node_1->pos >= 0 && wh.wh_axis_node_1->pos < actor.ar_num_nodes)
            group[static_cast<size_t>(wh.wh_axis_node_1->pos)] = wgid;
    }

    // For non-cinecam nd_no_ground_contact nodes (mirrors, door handles, trim) not directly
    // in a sub-panel forset, inherit the majority panel group of their connected neighbor nodes
    // so they stay attached to their door/panel instead of being orphaned and falling through the floor!
    for (int i = 0; i < actor.ar_num_nodes; ++i)
    {
        if (!actor.ar_nodes[i].nd_no_ground_contact || actor.ar_nodes[i].nd_cinecam_node)
            continue;
        if (group[static_cast<size_t>(i)] != 0)
            continue;
        if (i >= static_cast<int>(actor.ar_node_to_node_connections.size()))
            continue;
        int bestG = 1, bestCount = 0;
        std::unordered_map<int, int> counts;
        for (int nb : actor.ar_node_to_node_connections[static_cast<size_t>(i)])
        {
            if (nb >= 0 && nb < actor.ar_num_nodes && !actor.ar_nodes[nb].nd_no_ground_contact)
            {
                int ng = group[static_cast<size_t>(nb)];
                if (ng == 0) continue;
                int c = ++counts[ng];
                if (c > bestCount) { bestCount = c; bestG = ng; }
            }
        }
        if (bestCount > 0)
            group[static_cast<size_t>(i)] = bestG;
    }

    std::replace(group.begin(), group.end(), 0, 1);

    // Split disconnected sub-panels sharing one flexbody forset (e.g. Left Door + Right Door)
    // via connected components, while keeping ALL group==1 chassis/cinecam nodes unified!
    std::vector<int> splitGroup(group.size(), 0);
    int nextSplit = 2;
    std::vector<int> q;
    q.reserve(group.size());
    for (int i = 0; i < actor.ar_num_nodes; ++i)
    {
        if (splitGroup[static_cast<size_t>(i)] != 0) continue;
        const int origG = group[static_cast<size_t>(i)];
        if (origG == 1)
        {
            splitGroup[static_cast<size_t>(i)] = 1;
            continue;
        }
        const int myId = (origG >= 1000) ? origG : nextSplit++;
        splitGroup[static_cast<size_t>(i)] = myId;
        q.clear();
        q.push_back(i);
        for (size_t head = 0; head < q.size(); ++head)
        {
            int u = q[head];
            if (u < 0 || u >= static_cast<int>(actor.ar_node_to_node_connections.size())) continue;
            for (int v : actor.ar_node_to_node_connections[static_cast<size_t>(u)])
            {
                if (v >= 0 && v < actor.ar_num_nodes &&
                    splitGroup[static_cast<size_t>(v)] == 0 &&
                    group[static_cast<size_t>(v)] == origG)
                {
                    splitGroup[static_cast<size_t>(v)] = myId;
                    q.push_back(v);
                }
            }
        }
    }
    return splitGroup;
}

static bool IsPanelAttachment(const Actor& actor, const beam_t& beam, int firstGroup, int secondGroup)
{
    if (firstGroup != secondGroup) return true;
    if (!actor.ar_flexbody_defs.empty() || firstGroup >= 1000) return false;
    // Classic rigs without panel node sets declare their attachments in the beam definitions.
    return beam.detacher_group != 0 || beam.bm_type == BEAM_HYDRO ||
        beam.bounded == SHOCK1 || beam.bounded == SHOCK2 || beam.bounded == SHOCK3;
}

} // namespace

void Actor::TearOffPanelForBeam(int cmdBeamIdx)
{
    if (!ar_nodes || !ar_beams || cmdBeamIdx < 0 || cmdBeamIdx >= ar_num_beams)
        return;
    beam_t& cb = ar_beams[cmdBeamIdx];
    if (!cb.p1 || !cb.p2)
        return;

    const std::vector<int> panelGroup = BuildNodePanelGroups(*this);
    const int n1 = cb.p1->pos;
    const int n2 = cb.p2->pos;
    int g1 = (n1 >= 0 && n1 < ar_num_nodes) ? panelGroup[static_cast<size_t>(n1)] : 1;
    int g2 = (n2 >= 0 && n2 < ar_num_nodes) ? panelGroup[static_cast<size_t>(n2)] : 1;
    // Pick the non-chassis detachable panel group (g != 1, not a wheel group < 1000)
    int doorG = (g2 != 1 && g2 < 1000) ? g2 : ((g1 != 1 && g1 < 1000) ? g1 : -1);

    // Break this command beam and mark endpoints damaged
    cb.bm_broken = true;
    cb.bm_disabled = true;
    cb.p1->nd_damaged = true;
    cb.p2->nd_damaged = true;

    // Emit crisp hinge snap sparks + paint chips right at the torn door!
    if (ar_spark_events.size() < 20)
        ar_spark_events.push_back({cb.p2->AbsPosition, cb.p2->Velocity, 0.85f, 2u});

    if (doorG > 1 && doorG < 1000)
    {
        // Strict safety guard: verify doorG is an actual small isolated door/hatch sub-panel
        // (NEVER a shared cab/body flexbody, NEVER contains cinecam/wheel/chassis core nodes!).
        int doorNodeCount = 0;
        bool hasCriticalNode = false;
        for (int i = 0; i < ar_num_nodes; ++i)
        {
            if (panelGroup[static_cast<size_t>(i)] == doorG)
            {
                ++doorNodeCount;
                if (ar_nodes[i].nd_cinecam_node || ar_nodes[i].nd_tyre_node ||
                    i == ar_main_camera_node_pos || i == ar_main_camera_node_dir || i == ar_main_camera_node_roll)
                {
                    hasCriticalNode = true;
                    break;
                }
            }
        }
        const int maxIsolatedPanelNodes = std::min(36, std::max(12, ar_num_nodes / 5));
        if (!hasCriticalNode && doorNodeCount >= 2 && doorNodeCount <= maxIsolatedPanelNodes)
        {
            // Only shear beams directly attaching this isolated door panel to the body
            // (NEVER cascade-shear unrelated vehicle detacher_group beams!).
            for (int i = 0; i < ar_num_beams; ++i)
            {
                beam_t& b = ar_beams[i];
                if (b.bm_disabled || !b.p1 || !b.p2) continue;
                const int bg1 = panelGroup[static_cast<size_t>(b.p1->pos)];
                const int bg2 = panelGroup[static_cast<size_t>(b.p2->pos)];
                if ((bg1 == doorG && bg2 != doorG) || (bg2 == doorG && bg1 != doorG))
                {
                    b.bm_broken = true;
                    b.bm_disabled = true;
                    b.p1->nd_damaged = true;
                    b.p2->nd_damaged = true;
                }
            }
            // Ensure every node of the torn-off door collides cleanly with the ground instead of falling through!
            for (int i = 0; i < ar_num_nodes; ++i)
            {
                if (panelGroup[static_cast<size_t>(i)] == doorG)
                {
                    ar_nodes[i].nd_no_ground_contact = false;
                    ar_nodes[i].nd_damaged = true;
                }
            }
        }
    }
}

void Actor::Disassemble()
{
    if (!ar_nodes || !ar_beams || ar_num_nodes <= 0) return;
    CalculateAveragePosition();
    const Vector3 center = m_avg_node_position;
    const std::vector<int> panelGroup = BuildNodePanelGroups(*this);

    // 1. Detach all wheels cleanly
    for (int w = 0; w < ar_num_wheels; ++w)
        ar_wheels[w].wh_is_detached = true;

    // Retain the beams that give each detached panel and wheel its shape.
    for (int i = 0; i < ar_num_beams; ++i)
    {
        beam_t& b = ar_beams[i];
        if (b.bm_disabled || !b.p1 || !b.p2) continue;

        const int g1 = panelGroup[static_cast<size_t>(b.p1->pos)];
        const int g2 = panelGroup[static_cast<size_t>(b.p2->pos)];
        // Bounded wheel spokes, hydros and shocks may be structural members of one panel.
        if (IsPanelAttachment(*this, b, g1, g2))
        {
            b.bm_broken = true;
            b.bm_disabled = true;
            b.p1->nd_damaged = true;
            b.p2->nd_damaged = true;
        }
    }

    // Ensure no detached non-cinecam node can ever fall endlessly through the floor!
    for (int i = 0; i < ar_num_nodes; ++i)
    {
        if (ar_nodes[i].nd_no_ground_contact && !ar_nodes[i].nd_cinecam_node)
        {
            if (GetNumActiveConnectedBeams(i) == 0 || panelGroup[static_cast<size_t>(i)] != 1)
                ar_nodes[i].nd_no_ground_contact = false;
        }
    }

    // 3. Coherent per-panel gentle outward nudge so detached panels separate cleanly onto the ground
    std::unordered_map<int, Vector3> groupCenters;
    std::unordered_map<int, int> groupCounts;
    for (int i = 0; i < ar_num_nodes; ++i)
    {
        int g = panelGroup[static_cast<size_t>(i)];
        groupCenters[g] += ar_nodes[i].AbsPosition;
        groupCounts[g] += 1;
    }
    for (auto& kv : groupCenters)
        kv.second /= static_cast<float>(std::max(1, groupCounts[kv.first]));

    for (int i = 0; i < ar_num_nodes; ++i)
    {
        if (ar_nodes[i].nd_immovable) continue;
        int g = panelGroup[static_cast<size_t>(i)];
        if (g == 1) continue; // Keep main chassis grounded while sub-panels pop off cleanly
        Vector3 dir = groupCenters[g] - center;
        float dist = dir.length();
        if (dist > 0.05f) dir /= dist;
        else dir = Vector3(0.0f, 1.0f, 0.0f);
        ar_nodes[i].Velocity += dir * 2.2f + Vector3(0.0f, 1.2f, 0.0f);
    }
}

void Actor::Explode()
{
    if (!ar_nodes || !ar_beams || ar_num_nodes <= 0) return;
    CalculateAveragePosition();
    const Vector3 blastOrigin = m_avg_node_position - Vector3(0.0f, 0.35f, 0.0f);
    const std::vector<int> panelGroup = BuildNodePanelGroups(*this);

    // 1. Detach all wheels cleanly and kill residual drive torque/spin
    for (int w = 0; w < ar_num_wheels; ++w)
    {
        ar_wheels[w].wh_is_detached = true;
        ar_wheels[w].wh_torque = 0.0f;
        ar_wheels[w].wh_speed = 0.0f;
        ar_wheels[w].wh_avg_speed = 0.0f;
        ar_wheels[w].wh_last_torque = 0.0f;
        ar_wheels[w].wh_last_retorque = 0.0f;
    }

    // Surviving beams deform under impact through the normal soft-body solver.
    for (int i = 0; i < ar_num_beams; ++i)
    {
        beam_t& b = ar_beams[i];
        if (b.bm_disabled || !b.p1 || !b.p2) continue;

        const int g1 = panelGroup[static_cast<size_t>(b.p1->pos)];
        const int g2 = panelGroup[static_cast<size_t>(b.p2->pos)];

        if (IsPanelAttachment(*this, b, g1, g2))
        {
            b.bm_broken = true;
            b.bm_disabled = true;
        }

    }

    // Ensure no detached non-cinecam node ever falls endlessly through the floor (which also prevented
    // exploded_AABB from expanding to -80m below the map and falsely overlapping neighboring cars!)
    for (int i = 0; i < ar_num_nodes; ++i)
    {
        if (ar_nodes[i].nd_no_ground_contact && !ar_nodes[i].nd_cinecam_node)
        {
            if (GetNumActiveConnectedBeams(i) == 0 || panelGroup[static_cast<size_t>(i)] != 1)
                ar_nodes[i].nd_no_ground_contact = false;
        }
    }

    // 3. Compute coherent per-panel blast velocity + subtle per-node crumple impulse
    std::unordered_map<int, Vector3> groupCenters;
    std::unordered_map<int, int> groupCounts;
    for (int i = 0; i < ar_num_nodes; ++i)
    {
        int g = panelGroup[static_cast<size_t>(i)];
        groupCenters[g] += ar_nodes[i].AbsPosition;
        groupCounts[g] += 1;
    }
    for (auto& kv : groupCenters)
        kv.second /= static_cast<float>(std::max(1, groupCounts[kv.first]));

    for (int i = 0; i < ar_num_nodes; ++i)
    {
        if (ar_nodes[i].nd_immovable) continue;
        ar_nodes[i].nd_damaged = true;

        int g = panelGroup[static_cast<size_t>(i)];
        if (g == 1)
        {
            // BeamNG-style in-place detonation: main chassis stays grounded on its position
            // with a realistic vertical blast shudder & crumple (never flies away across the map!)
            float micro = 0.8f + 0.4f * static_cast<float>((i * 29) % 100) * 0.01f;
            ar_nodes[i].Velocity += Vector3(0.0f, 1.8f * micro, 0.0f);
            continue;
        }

        // Detachable panels (hood, doors, bumpers, tailgate) and wheels blast violently outward
        // relative to the car's own position!
        Vector3 gDelta = groupCenters[g] - blastOrigin;
        float gDist = gDelta.length();
        Vector3 gDir = (gDist > 0.05f) ? (gDelta / gDist) : Vector3(0.0f, 1.0f, 0.0f);

        const bool isWheelGroup = (g >= 1000);
        float baseSpeed = isWheelGroup
            ? Math::Clamp(7.2f / (gDist + 0.65f), 4.0f, 7.2f)
            : Math::Clamp(12.5f / (gDist + 0.55f), 6.5f, 12.5f);
        float upBoost = isWheelGroup ? 2.9f : 4.6f;

        Vector3 relPanel = ar_nodes[i].AbsPosition - groupCenters[g];
        Vector3 spinAxis = gDir.crossProduct(Vector3::UNIT_Y);
        if (spinAxis.squaredLength() < 0.01f) spinAxis = Vector3::UNIT_X;
        else spinAxis.normalise();
        // Low tumble spin on detached wheels so they settle naturally instead of driving away upright!
        Vector3 spinVel = spinAxis.crossProduct(relPanel) * (isWheelGroup ? 0.65f : 3.8f);

        if (isWheelGroup)
            ar_nodes[i].Velocity *= 0.25f;
        ar_nodes[i].Velocity += gDir * baseSpeed + Vector3(0.0f, upBoost, 0.0f) + spinVel;
    }

    ar_exploded = true;
    ar_fuel_level = 0.0f;
    ar_fire_zone = 3;
    ar_fire_intensity = 0.95f;
    ar_fire_burn_rem = 12.0f;
    ar_engine_seized = true;
    if (ar_engine)
    {
        ar_engine->setAcc(0.0f);
        ar_engine->setRPM(0.0f);
        ar_engine->setDamagePowerScale(0.0f);
        ar_engine->setEngineDestroyed(true);
    }
    ar_explosion_events.push_back(ExplosionEvent{blastOrigin, 6.5f});
}

void Actor::ApplyExternalBlastImpulse(const Vector3& blastOrigin, float blastRadius, float blastStrength)
{
    if (!ar_nodes || ar_num_nodes <= 0) return;
    CalculateAveragePosition();
    const float centerDist = m_avg_node_position.distance(blastOrigin);
    if (centerDist > blastRadius + 3.5f) return;

    // If very close to an exploding vehicle (< 6m), shatter facing glass/panels and dent body
    const bool closeRange = (centerDist < 6.5f);
    for (int i = 0; i < ar_num_nodes; ++i)
    {
        if (ar_nodes[i].nd_immovable) continue;
        Vector3 delta = ar_nodes[i].AbsPosition - blastOrigin;
        float dist = delta.length();
        if (dist > blastRadius) continue;

        Vector3 dir = (dist > 0.05f) ? (delta / dist) : Vector3(0.0f, 1.0f, 0.0f);
        float falloff = (1.0f - dist / blastRadius);
        float dv = Math::Clamp(blastStrength * falloff * falloff / (dist * 0.45f + 0.8f), 0.0f, 16.0f);
        ar_nodes[i].Velocity += dir * dv + Vector3(0.0f, dv * 0.32f, 0.0f);
        if (closeRange && dist < 6.0f)
            ar_nodes[i].nd_damaged = true;
    }
}

std::string Actor::GetDrivetrainString() const
{
    if (!ar_engine) return "TRAILER";
    if (ar_num_wheels <= 0 || !ar_nodes) return "N/A";
    Vector3 fwd = GetDirection();
    Vector3 center = m_avg_node_position;
    bool hasFront = false;
    bool hasRear = false;
    for (int i = 0; i < ar_num_wheels; ++i)
    {
        if (ar_wheels[i].wh_propulsed == WheelPropulsion::NONE) continue;
        if (!ar_wheels[i].wh_axis_node_0 || !ar_wheels[i].wh_axis_node_1) continue;
        Vector3 wpos = 0.5f * (ar_wheels[i].wh_axis_node_0->AbsPosition + ar_wheels[i].wh_axis_node_1->AbsPosition);
        float proj = (wpos - center).dotProduct(fwd);
        if (proj >= 0.0f) hasFront = true;
        else hasRear = true;
    }
    if (hasFront && hasRear) return "AWD";
    if (hasFront) return "FWD";
    if (hasRear) return "RWD";
    return "2WD";
}

Ogre::Vector3 Actor::GetCouplerWorldPos(int idx) const
{
    if (!ar_nodes || idx < 0 || idx >= static_cast<int>(ar_couplers.size()))
        return m_avg_node_position;
    const auto& cd = ar_couplers[static_cast<size_t>(idx)];
    if (cd.nodeA == NODENUM_INVALID || cd.nodeA >= ar_num_nodes)
        return m_avg_node_position;
    if (cd.nodeB != NODENUM_INVALID && cd.nodeB < ar_num_nodes)
        return 0.5f * (ar_nodes[cd.nodeA].AbsPosition + ar_nodes[cd.nodeB].AbsPosition);
    return ar_nodes[cd.nodeA].AbsPosition;
}

Ogre::Vector3 Actor::GetCouplerVelocity(int idx) const
{
    if (!ar_nodes || idx < 0 || idx >= static_cast<int>(ar_couplers.size()))
        return Ogre::Vector3::ZERO;
    const auto& cd = ar_couplers[static_cast<size_t>(idx)];
    if (cd.nodeA == NODENUM_INVALID || cd.nodeA >= ar_num_nodes)
        return Ogre::Vector3::ZERO;
    if (cd.nodeB != NODENUM_INVALID && cd.nodeB < ar_num_nodes)
        return 0.5f * (ar_nodes[cd.nodeA].Velocity + ar_nodes[cd.nodeB].Velocity);
    return ar_nodes[cd.nodeA].Velocity;
}

float Actor::GetCouplerEffectiveMass(int idx) const
{
    if (!ar_nodes || idx < 0 || idx >= static_cast<int>(ar_couplers.size()))
        return 100.0f;
    const auto& cd = ar_couplers[static_cast<size_t>(idx)];
    if (cd.nodeA == NODENUM_INVALID || cd.nodeA >= ar_num_nodes)
        return 100.0f;
    if (cd.nodeB != NODENUM_INVALID && cd.nodeB < ar_num_nodes)
        return std::max(10.0f, ar_nodes[cd.nodeA].mass + ar_nodes[cd.nodeB].mass);
    return std::max(10.0f, ar_nodes[cd.nodeA].mass);
}

void Actor::AddCouplerForce(int idx, const Ogre::Vector3& force)
{
    if (!ar_nodes || idx < 0 || idx >= static_cast<int>(ar_couplers.size()))
        return;
    const auto& cd = ar_couplers[static_cast<size_t>(idx)];
    if (cd.nodeA == NODENUM_INVALID || cd.nodeA >= ar_num_nodes)
        return;
    if (cd.nodeB != NODENUM_INVALID && cd.nodeB < ar_num_nodes)
    {
        ar_nodes[cd.nodeA].Forces += force * 0.5f;
        ar_nodes[cd.nodeB].Forces += force * 0.5f;
    }
    else
    {
        ar_nodes[cd.nodeA].Forces += force;
    }
}

// ----------------------------------------------------------------------------
// Multiplayer Soft-Body Network Sync (RoRnet half-float node compression + proxy)
// ----------------------------------------------------------------------------
namespace {

static constexpr uint32_t ROR_NET_MAGIC = 0x31524F52u; // "ROR1"

#pragma pack(push, 1)
struct NetStateHeader
{
    uint32_t magic;
    uint32_t timestamp_ms;
    uint16_t non_tyre_count;
    uint16_t wheel_count;
    float    center_pos[3];
    float    forward_dir[3];
    float    up_dir[3];
    float    rpm;
    float    throttle;
    float    brake;
    float    steer;
    float    wheel_speed;
    int16_t  gear;
    uint16_t flags;
};
#pragma pack(pop)

enum NetStateFlags : uint16_t
{
    NF_ENGINE_RUN   = 1u << 0,
    NF_ENGINE_CONT  = 1u << 1,
    NF_PBRAKE       = 1u << 2,
    NF_HEADLIGHTS   = 1u << 3,
    NF_BRAKING      = 1u << 4,
    NF_REVERSE      = 1u << 5,
    NF_BLINK_LEFT   = 1u << 6,
    NF_BLINK_RIGHT  = 1u << 7,
    NF_BLINK_WARN   = 1u << 8,
};

static uint16_t FloatToHalf(float f)
{
    uint32_t x = 0;
    std::memcpy(&x, &f, 4);
    const uint32_t sign = (x >> 16) & 0x8000u;
    int exp = static_cast<int>((x >> 23) & 0xFFu) - 127 + 15;
    uint32_t mant = x & 0x007FFFFFu;
    if (exp <= 0)
    {
        if (exp < -10) return static_cast<uint16_t>(sign);
        mant = (mant | 0x00800000u) >> (1 - exp);
        return static_cast<uint16_t>(sign | ((mant + 0x00001000u) >> 13));
    }
    if (exp >= 31)
        return static_cast<uint16_t>(sign | 0x7BFFu);
    return static_cast<uint16_t>(sign | (static_cast<uint32_t>(exp) << 10) | ((mant + 0x00001000u) >> 13));
}

static float HalfToFloat(uint16_t h)
{
    const uint32_t sign = (static_cast<uint32_t>(h & 0x8000u)) << 16;
    uint32_t exp = (h >> 10) & 0x1Fu;
    uint32_t mant = h & 0x03FFu;
    uint32_t out = 0;
    if (exp == 0)
    {
        if (mant == 0)
        {
            out = sign;
        }
        else
        {
            exp = 1;
            while ((mant & 0x0400u) == 0) { mant <<= 1; --exp; }
            mant &= 0x03FFu;
            out = sign | ((exp + (127 - 15)) << 23) | (mant << 13);
        }
    }
    else if (exp == 31)
    {
        out = sign | 0x7F800000u | (mant << 13);
    }
    else
    {
        out = sign | ((exp + (127 - 15)) << 23) | (mant << 13);
    }
    float f = 0.0f;
    std::memcpy(&f, &out, 4);
    return f;
}

static Matrix3 BuildOrthonormalFrame(const Vector3& fwdIn, const Vector3& upIn)
{
    Vector3 fwd = fwdIn;
    if (fwd.squaredLength() < 1e-8f) fwd = Vector3::UNIT_X;
    else fwd /= std::sqrt(fwd.squaredLength());

    Vector3 up = upIn;
    if (up.squaredLength() < 1e-8f) up = Vector3::UNIT_Y;
    else up /= std::sqrt(up.squaredLength());

    Vector3 right = fwd.crossProduct(up);
    if (right.squaredLength() < 1e-8f)
    {
        Vector3 alt = (std::fabs(fwd.y) < 0.9f) ? Vector3::UNIT_Y : Vector3::UNIT_Z;
        right = fwd.crossProduct(alt);
    }
    right /= std::sqrt(right.squaredLength());
    Vector3 orthoUp = right.crossProduct(fwd);
    orthoUp /= std::sqrt(std::max(1e-12f, orthoUp.squaredLength()));

    Matrix3 m;
    m.SetColumn(0, fwd);
    m.SetColumn(1, orthoUp);
    m.SetColumn(2, right);
    return m;
}

} // namespace

void Actor::BuildNetworkNodeTable()
{
    m_net_non_tyre_nodes.clear();
    m_net_non_tyre_nodes.reserve(ar_num_nodes);
    for (int i = 0; i < ar_num_nodes; ++i)
    {
        if (!ar_nodes[i].nd_tyre_node)
            m_net_non_tyre_nodes.push_back(i);
    }
    if (!m_net_rest_basis_ready && ar_num_nodes > 0 && ar_initial_node_positions.size() >= static_cast<size_t>(ar_num_nodes))
    {
        Vector3 restCenter = Vector3::ZERO;
        int cnt = 0;
        if (!ar_orbit_nodes.empty())
        {
            for (NodeNum_t ni : ar_orbit_nodes)
                if (ni >= 0 && ni < ar_num_nodes) { restCenter += ar_initial_node_positions[ni]; ++cnt; }
        }
        if (cnt == 0)
        {
            for (int i = 0; i < ar_num_nodes; ++i) restCenter += ar_initial_node_positions[i];
            cnt = ar_num_nodes;
        }
        m_net_rest_center = restCenter / static_cast<float>(std::max(1, cnt));
        Vector3 restFwd = Vector3::UNIT_X;
        Vector3 restUp = Vector3::UNIT_Y;
        if (ar_main_camera_node_pos >= 0 && ar_main_camera_node_pos < ar_num_nodes &&
            ar_main_camera_node_dir >= 0 && ar_main_camera_node_dir < ar_num_nodes &&
            ar_main_camera_node_roll >= 0 && ar_main_camera_node_roll < ar_num_nodes)
        {
            const Vector3& p0 = ar_initial_node_positions[ar_main_camera_node_pos];
            const Vector3& pD = ar_initial_node_positions[ar_main_camera_node_dir];
            const Vector3& pR = ar_initial_node_positions[ar_main_camera_node_roll];
            restFwd = (p0 - pD);
            restUp = ar_camera_up_sign * restFwd.crossProduct(p0 - pR);
        }
        Matrix3 restBasis = BuildOrthonormalFrame(restFwd, restUp);
        m_net_rest_inv_basis = Matrix3(
            restBasis.m[0][0], restBasis.m[1][0], restBasis.m[2][0],
            restBasis.m[0][1], restBasis.m[1][1], restBasis.m[2][1],
            restBasis.m[0][2], restBasis.m[1][2], restBasis.m[2][2]);
        m_net_rest_basis_ready = true;
    }
}

void Actor::SetNetworked(bool networked)
{
    if (networked)
    {
        ar_state = ActorState::NETWORKED_OK;
        m_net_snapshots.clear();
        m_net_clock_synced = false;
        m_net_proxy_mode = false;
        BuildNetworkNodeTable();
    }
    else
    {
        ar_state = ActorState::LOCAL_SIMULATED;
        m_net_snapshots.clear();
        m_net_clock_synced = false;
        m_net_proxy_mode = false;
    }
}

int Actor::GetNetNonTyreNodeCount() const
{
    if (m_net_non_tyre_nodes.empty() && ar_num_nodes > 0)
    {
        m_net_non_tyre_nodes.reserve(ar_num_nodes);
        for (int i = 0; i < ar_num_nodes; ++i)
            if (!ar_nodes[i].nd_tyre_node)
                m_net_non_tyre_nodes.push_back(i);
    }
    return static_cast<int>(m_net_non_tyre_nodes.size());
}

std::vector<uint8_t> Actor::PackNetworkState(uint32_t timestampMs) const
{
    std::vector<uint8_t> out;
    if (ar_num_nodes <= 0 || !ar_nodes) return out;

    const int nBody = GetNetNonTyreNodeCount();
    const int nWheels = ar_num_wheels;
    if (nBody <= 0) return out;

    const size_t dmgBytes = static_cast<size_t>((nBody + 7) / 8);
    const size_t totalSize =
        sizeof(NetStateHeader) +
        sizeof(float) * 3 +
        static_cast<size_t>(std::max(0, nBody - 1)) * 3 * sizeof(uint16_t) +
        static_cast<size_t>(nWheels) * sizeof(float) +
        dmgBytes;
    out.resize(totalSize, 0);

    NetStateHeader hdr{};
    hdr.magic = ROR_NET_MAGIC;
    hdr.timestamp_ms = timestampMs;
    hdr.non_tyre_count = static_cast<uint16_t>(nBody);
    hdr.wheel_count = static_cast<uint16_t>(nWheels);

    const Vector3 ctr = GetOrbitCenter();
    const Vector3 fwd = GetDirection();
    const Vector3 up = GetUp();
    hdr.center_pos[0] = ctr.x; hdr.center_pos[1] = ctr.y; hdr.center_pos[2] = ctr.z;
    hdr.forward_dir[0] = fwd.x; hdr.forward_dir[1] = fwd.y; hdr.forward_dir[2] = fwd.z;
    hdr.up_dir[0] = up.x; hdr.up_dir[1] = up.y; hdr.up_dir[2] = up.z;

    hdr.rpm = ar_engine ? ar_engine->getRPM() : 0.0f;
    hdr.throttle = ar_engine ? ar_engine->getAcc() : 0.0f;
    hdr.brake = ar_brake;
    hdr.steer = ar_hydro_dir_state;
    hdr.wheel_speed = ar_wheel_speed;
    hdr.gear = static_cast<int16_t>(ar_engine ? ar_engine->getGear() : 0);

    uint16_t flags = 0;
    if (ar_engine && ar_engine->isRunning()) flags |= NF_ENGINE_RUN;
    if (ar_engine && ar_engine->hasContact()) flags |= NF_ENGINE_CONT;
    if (ar_parking_brake) flags |= NF_PBRAKE;
    if (ar_headlights_on) flags |= NF_HEADLIGHTS;
    if (ar_brake > 0.05f) flags |= NF_BRAKING;
    if (hdr.gear < 0) flags |= NF_REVERSE;
    if (ar_blinker_mode == 1) flags |= NF_BLINK_LEFT;
    else if (ar_blinker_mode == 2) flags |= NF_BLINK_RIGHT;
    else if (ar_blinker_mode == 3) flags |= NF_BLINK_WARN;
    hdr.flags = flags;

    uint8_t* ptr = out.data();
    std::memcpy(ptr, &hdr, sizeof(hdr));
    ptr += sizeof(hdr);

    const Vector3 refPos = ar_nodes[m_net_non_tyre_nodes[0]].AbsPosition;
    float rp[3] = {refPos.x, refPos.y, refPos.z};
    std::memcpy(ptr, rp, sizeof(rp));
    ptr += sizeof(rp);

    for (int i = 1; i < nBody; ++i)
    {
        const Vector3 rel = ar_nodes[m_net_non_tyre_nodes[i]].AbsPosition - refPos;
        uint16_t h[3] = {FloatToHalf(rel.x), FloatToHalf(rel.y), FloatToHalf(rel.z)};
        std::memcpy(ptr, h, sizeof(h));
        ptr += sizeof(h);
    }

    for (int w = 0; w < nWheels; ++w)
    {
        float wrp = ar_wheels[w].wh_net_rp;
        std::memcpy(ptr, &wrp, sizeof(float));
        ptr += sizeof(float);
    }

    for (int i = 0; i < nBody; ++i)
    {
        if (ar_nodes[m_net_non_tyre_nodes[i]].nd_damaged)
            ptr[i >> 3] |= static_cast<uint8_t>(1u << (i & 7));
    }

    // Optional tagged command-progress trailer ("CM" + count + u8[count]) for MP door/crane/prop sync
    if (!ar_command_pairs.empty())
    {
        const uint8_t nCmd = static_cast<uint8_t>(std::min<size_t>(32, ar_command_pairs.size()));
        const size_t baseOff = out.size();
        out.resize(baseOff + 3 + nCmd);
        out[baseOff + 0] = 0x43; // 'C'
        out[baseOff + 1] = 0x4D; // 'M'
        out[baseOff + 2] = nCmd;
        for (uint8_t ci = 0; ci < nCmd; ++ci)
        {
            const float prog = Math::Clamp(ComputeCommandPairProgress(ar_command_pairs[ci]), 0.0f, 1.0f);
            out[baseOff + 3 + ci] = static_cast<uint8_t>(std::lround(prog * 255.0f));
        }
    }

    // Optional tagged damage/fluid/temp/fire/seizure trailer ("DM" + 10 u8s, backward-compatible with 8/10-byte readers)
    if (ar_engine_damage > 0.01f || ar_radiator_damage > 0.01f || ar_fuel_tank_damage > 0.01f ||
        ar_oil_level < 0.99f || ar_coolant_level < 0.99f || ar_fuel_level < 0.99f ||
        ar_coolant_leak_flow > 0.005f || ar_thermal_wear > 0.01f || ar_engine_seized ||
        ar_fire_intensity > 0.01f || ar_exploded || ar_engine_temp_c >= 100.0f)
    {
        const size_t baseOff = out.size();
        out.resize(baseOff + 12);
        out[baseOff + 0] = 0x44; // 'D'
        out[baseOff + 1] = 0x4D; // 'M'
        out[baseOff + 2] = static_cast<uint8_t>(std::lround(Math::Clamp(ar_engine_damage, 0.0f, 1.0f) * 255.0f));
        out[baseOff + 3] = static_cast<uint8_t>(std::lround(Math::Clamp(ar_radiator_damage, 0.0f, 1.0f) * 255.0f));
        out[baseOff + 4] = static_cast<uint8_t>(std::lround(Math::Clamp(ar_fuel_tank_damage, 0.0f, 1.0f) * 255.0f));
        out[baseOff + 5] = static_cast<uint8_t>(std::lround(Math::Clamp(ar_oil_level, 0.0f, 1.0f) * 255.0f));
        out[baseOff + 6] = static_cast<uint8_t>(std::lround(Math::Clamp(ar_coolant_level, 0.0f, 1.0f) * 255.0f));
        out[baseOff + 7] = static_cast<uint8_t>(std::lround(Math::Clamp(ar_fuel_level, 0.0f, 1.0f) * 255.0f));
        out[baseOff + 8] = static_cast<uint8_t>(std::lround(Math::Clamp(ar_engine_temp_c, 0.0f, 200.0f)));
        const uint8_t fi = static_cast<uint8_t>(std::lround(Math::Clamp(ar_fire_intensity, 0.0f, 1.0f) * 31.0f)) & 0x1Fu;
        const uint8_t fz = (ar_fire_zone & 0x03u) << 5;
        const uint8_t fx = ar_exploded ? 0x80u : 0x00u;
        out[baseOff + 9] = static_cast<uint8_t>(fi | fz | fx);
        out[baseOff + 10] = static_cast<uint8_t>(std::lround(Math::Clamp(ar_coolant_leak_flow, 0.0f, 1.0f) * 255.0f));
        const uint8_t tw6 = static_cast<uint8_t>(std::lround(Math::Clamp(ar_thermal_wear, 0.0f, 1.0f) * 63.0f)) & 0x3Fu;
        const uint8_t sf = (ar_engine_seized ? 0x01u : 0x00u) | (ar_oil_pressure_low ? 0x02u : 0x00u) | static_cast<uint8_t>(tw6 << 2);
        out[baseOff + 11] = sf;
    }

    return out;
}

bool Actor::PushNetworkState(const uint8_t* data, size_t size, double localNowMs)
{
    if (!data || size < sizeof(NetStateHeader) || ar_num_nodes <= 0 || !ar_nodes)
        return false;

    if (m_net_non_tyre_nodes.empty())
        BuildNetworkNodeTable();

    NetStateHeader hdr{};
    std::memcpy(&hdr, data, sizeof(hdr));
    if (hdr.magic != ROR_NET_MAGIC)
        return false;

    NetSnapshot snap;
    snap.recv_ms = localNowMs;
    snap.sender_ms = hdr.timestamp_ms;
    snap.center_pos = Vector3(hdr.center_pos[0], hdr.center_pos[1], hdr.center_pos[2]);
    snap.forward_dir = Vector3(hdr.forward_dir[0], hdr.forward_dir[1], hdr.forward_dir[2]);
    snap.up_dir = Vector3(hdr.up_dir[0], hdr.up_dir[1], hdr.up_dir[2]);
    snap.rpm = hdr.rpm;
    snap.throttle = hdr.throttle;
    snap.brake = hdr.brake;
    snap.steer = hdr.steer;
    snap.wheel_speed = hdr.wheel_speed;
    snap.gear = hdr.gear;
    snap.flags = hdr.flags;

    const int nBody = static_cast<int>(m_net_non_tyre_nodes.size());
    const size_t expectedFullSize =
        sizeof(NetStateHeader) +
        sizeof(float) * 3 +
        static_cast<size_t>(std::max(0, nBody - 1)) * 3 * sizeof(uint16_t) +
        static_cast<size_t>(ar_num_wheels) * sizeof(float) +
        static_cast<size_t>((nBody + 7) / 8);

    if (hdr.non_tyre_count == nBody && hdr.wheel_count == ar_num_wheels && size >= expectedFullSize)
    {
        snap.is_proxy = false;
        m_net_proxy_mode = false;
        const uint8_t* ptr = data + sizeof(NetStateHeader);
        float rp[3];
        std::memcpy(rp, ptr, sizeof(rp));
        ptr += sizeof(rp);
        const Vector3 refPos(rp[0], rp[1], rp[2]);

        snap.node_pos.resize(nBody);
        snap.node_pos[0] = refPos;
        for (int i = 1; i < nBody; ++i)
        {
            uint16_t h[3];
            std::memcpy(h, ptr, sizeof(h));
            ptr += sizeof(h);
            snap.node_pos[i] = refPos + Vector3(HalfToFloat(h[0]), HalfToFloat(h[1]), HalfToFloat(h[2]));
        }

        snap.wheel_rp.resize(ar_num_wheels);
        for (int w = 0; w < ar_num_wheels; ++w)
        {
            std::memcpy(&snap.wheel_rp[w], ptr, sizeof(float));
            ptr += sizeof(float);
        }

        const size_t dmgBytes = static_cast<size_t>((nBody + 7) / 8);
        snap.damaged_bits.assign(ptr, ptr + dmgBytes);
        ptr += dmgBytes;

        size_t consumed = static_cast<size_t>(ptr - data);
        if (size >= consumed + 3 && ptr[0] == 0x43 && ptr[1] == 0x4D)
        {
            const uint8_t nCmd = ptr[2];
            if (size >= consumed + 3 + nCmd)
            {
                snap.cmd_progress.assign(ptr + 3, ptr + 3 + nCmd);
                ptr += 3 + nCmd;
                consumed = static_cast<size_t>(ptr - data);
            }
        }
        if (size >= consumed + 8 && ptr[0] == 0x44 && ptr[1] == 0x4D)
        {
            snap.has_damage_state = true;
            snap.eng_dmg = ptr[2];
            snap.rad_dmg = ptr[3];
            snap.fuel_dmg = ptr[4];
            snap.oil_lvl = ptr[5];
            snap.coolant_lvl = ptr[6];
            snap.fuel_lvl = ptr[7];
            if (size >= consumed + 10)
            {
                snap.temp_u8 = ptr[8];
                snap.fire_u8 = ptr[9];
            }
            if (size >= consumed + 12)
            {
                snap.has_ext_damage_state = true;
                snap.coolant_flow_u8 = ptr[10];
                snap.state_flags_u8 = ptr[11];
            }
        }
    }
    else
    {
        snap.is_proxy = true;
        m_net_proxy_mode = true;
    }

    if (!m_net_clock_synced)
    {
        m_net_time_offset_ms = static_cast<double>(snap.sender_ms) - localNowMs - 55.0;
        m_net_jitter_ms = 12.0;
        m_net_last_recv_ms = localNowMs;
        m_net_last_sender_ms = snap.sender_ms;
        m_net_clock_synced = true;
    }
    else
    {
        const double arrivalDelta = localNowMs - m_net_last_recv_ms;
        const double senderDelta = static_cast<double>(static_cast<int64_t>(snap.sender_ms) - static_cast<int64_t>(m_net_last_sender_ms));
        if (arrivalDelta > 0.0 && arrivalDelta < 1000.0 && senderDelta > 0.0 && senderDelta < 1000.0)
        {
            const double d = std::fabs(arrivalDelta - senderDelta);
            m_net_jitter_ms += (d - m_net_jitter_ms) * 0.15;
            m_net_jitter_ms = Math::Clamp(m_net_jitter_ms, 5.0, 90.0);
        }
        m_net_last_recv_ms = localNowMs;
        m_net_last_sender_ms = snap.sender_ms;
    }

    if (!m_net_snapshots.empty() && snap.sender_ms <= m_net_snapshots.back().sender_ms)
    {
        if (m_net_snapshots.back().sender_ms - snap.sender_ms < 10000u)
            return true;
        m_net_snapshots.clear();
        m_net_time_offset_ms = static_cast<double>(snap.sender_ms) - localNowMs - 55.0;
    }

    m_net_snapshots.push_back(std::move(snap));
    if (m_net_snapshots.size() > 20)
        m_net_snapshots.erase(m_net_snapshots.begin(), m_net_snapshots.begin() + (m_net_snapshots.size() - 20));
    return true;
}

void Actor::ApplyNetworkWheelsAndState(const NetSnapshot& s1, const NetSnapshot& s2, float t, double dtSec)
{
    const float clampedT = Math::Clamp(t, 0.0f, 1.0f);
    ar_brake = s1.brake + clampedT * (s2.brake - s1.brake);
    ar_hydro_dir_state = s1.steer + clampedT * (s2.steer - s1.steer);
    ar_wheel_speed = s1.wheel_speed + clampedT * (s2.wheel_speed - s1.wheel_speed);
    ar_parking_brake = (s2.flags & NF_PBRAKE) != 0;
    ar_headlights_on = (s2.flags & NF_HEADLIGHTS) != 0;
    if (s2.flags & NF_BLINK_WARN) ar_blinker_mode = 3;
    else if (s2.flags & NF_BLINK_LEFT) ar_blinker_mode = 1;
    else if (s2.flags & NF_BLINK_RIGHT) ar_blinker_mode = 2;
    else ar_blinker_mode = 0;

    if (ar_blinker_mode != 0)
    {
        ar_blinker_timer += static_cast<float>(std::max(0.0, dtSec));
        ar_blinker_phase = (std::fmod(ar_blinker_timer, 0.76f) < 0.38f);
    }
    else
    {
        ar_blinker_timer = 0.0f;
        ar_blinker_phase = false;
    }

    if (ar_engine)
    {
        const float rpm = s1.rpm + clampedT * (s2.rpm - s1.rpm);
        const float thr = s1.throttle + clampedT * (s2.throttle - s1.throttle);
        ar_engine->pushNetworkState(
            rpm, thr, s2.gear,
            (s2.flags & NF_ENGINE_RUN) != 0,
            (s2.flags & NF_ENGINE_CONT) != 0);
    }

    // Apply synchronized engine/radiator/fuel damage, fluid levels, temp & fire/explosion on remote peer!
    if (s2.has_damage_state)
    {
        ar_engine_damage = static_cast<float>(s2.eng_dmg) / 255.0f;
        ar_radiator_damage = static_cast<float>(s2.rad_dmg) / 255.0f;
        ar_fuel_tank_damage = static_cast<float>(s2.fuel_dmg) / 255.0f;
        ar_oil_level = static_cast<float>(s2.oil_lvl) / 255.0f;
        ar_coolant_level = static_cast<float>(s2.coolant_lvl) / 255.0f;
        ar_fuel_level = static_cast<float>(s2.fuel_lvl) / 255.0f;
        ar_engine_temp_c = static_cast<float>(s2.temp_u8);
        ar_fire_intensity = static_cast<float>(s2.fire_u8 & 0x1Fu) / 31.0f;
        ar_fire_zone = static_cast<uint8_t>((s2.fire_u8 >> 5) & 0x03u);
        const bool nowExploded = (s2.fire_u8 & 0x80u) != 0;
        if (nowExploded && !ar_exploded)
        {
            ar_explosion_events.push_back(ExplosionEvent{GetFuelTankPosition(), 6.0f});
        }
        ar_exploded = nowExploded;
        if (s2.has_ext_damage_state)
        {
            ar_coolant_leak_flow = static_cast<float>(s2.coolant_flow_u8) / 255.0f;
            ar_engine_seized = (s2.state_flags_u8 & 0x01u) != 0;
            ar_oil_pressure_low = (s2.state_flags_u8 & 0x02u) != 0;
            ar_thermal_wear = static_cast<float>((s2.state_flags_u8 >> 2) & 0x3Fu) / 63.0f;
        }
        else
        {
            const float thresh = s_thermal_cfg.rad_damage_leak_thresh;
            ar_coolant_leak_flow = (ar_radiator_damage > thresh && ar_coolant_level > 0.002f)
                ? Math::Clamp((ar_radiator_damage - thresh) / std::max(0.05f, 1.0f - thresh), 0.05f, 1.0f)
                : 0.0f;
            ar_oil_pressure_low = (ar_oil_level < 0.28f) || (ar_engine_damage > 0.62f);
            ar_engine_seized = ar_exploded || (ar_engine_damage >= 0.78f);
        }
        if (ar_engine)
        {
            const bool dead = ar_exploded || ar_engine_seized || (ar_engine_damage >= 0.78f || ar_fuel_level <= 0.005f ||
                               (ar_oil_level <= 0.005f && ar_engine_damage > 0.25f));
            ar_engine->setEngineDestroyed(dead);
        }
    }
    else
    {
        ar_engine_damage = 0.0f;
        ar_radiator_damage = 0.0f;
        ar_fuel_tank_damage = 0.0f;
        ar_oil_level = 1.0f;
        ar_coolant_level = 1.0f;
        ar_fuel_level = 1.0f;
        ar_engine_temp_c = s_thermal_cfg.normal_temp_c;
        ar_coolant_leak_flow = 0.0f;
        ar_coolant_pressure = 0.0f;
        ar_thermal_wear = 0.0f;
        ar_fire_intensity = 0.0f;
        ar_fire_zone = 0;
        ar_exploded = false;
        ar_engine_seized = false;
        ar_oil_pressure_low = false;
        if (ar_engine)
            ar_engine->setEngineDestroyed(false);
    }

    // Apply synchronized command-pair progress (doors, hatches, cranes, hydraulics) on remote peer
    if (!s2.cmd_progress.empty() && !ar_command_pairs.empty())
    {
        const size_t nCmd = std::min(ar_command_pairs.size(), s2.cmd_progress.size());
        m_net_cmd_progress.resize(nCmd, 0.0f);
        for (size_t ci = 0; ci < nCmd; ++ci)
        {
            const float p2 = static_cast<float>(s2.cmd_progress[ci]) / 255.0f;
            const float p1 = (ci < s1.cmd_progress.size()) ? (static_cast<float>(s1.cmd_progress[ci]) / 255.0f) : p2;
            const float p = p1 + clampedT * (p2 - p1);
            m_net_cmd_progress[ci] = p;
            const auto& cp = ar_command_pairs[ci];
            if (cp.isRotator && cp.rotatorIndex >= 0 && cp.rotatorIndex < ar_num_rotators)
            {
                ar_rotators[cp.rotatorIndex].angle = (p - 0.5f) * 6.2831853f;
            }
            else
            {
                for (const auto& br : cp.beamRefs)
                {
                    if (br.beamIdx >= 0 && br.beamIdx < ar_num_beams)
                    {
                        auto& b = ar_beams[br.beamIdx];
                        const float span = std::max(0.001f, br.longBound - br.shortBound);
                        const float ratio = br.swapped ? (br.longBound - p * span) : (br.shortBound + p * span);
                        b.L = b.refL * ratio;
                    }
                }
            }
        }
    }
}

void Actor::UpdateNetworkInterpolation(double localNowMs)
{
    if (ar_state != ActorState::NETWORKED_OK || ar_num_nodes <= 0 || !ar_nodes || m_net_snapshots.empty())
        return;

    const double frameDtSec = (m_net_last_interp_ms > 0.0)
        ? Math::Clamp((localNowMs - m_net_last_interp_ms) * 0.001, 0.0, 0.1)
        : 0.016;
    m_net_last_interp_ms = localNowMs;

    size_t idx = 0;
    float tratio = 0.0f;
    if (m_net_snapshots.size() >= 2)
    {
        double renderTime = localNowMs + m_net_time_offset_ms;
        const double firstT = static_cast<double>(m_net_snapshots.front().sender_ms);
        const double lastT = static_cast<double>(m_net_snapshots.back().sender_ms);

        const double targetDelay = Math::Clamp(28.0 + m_net_jitter_ms * 1.25, 28.0, 95.0);
        const double targetRenderTime = lastT - targetDelay;
        const double err = targetRenderTime - renderTime;
        if (std::fabs(err) > 180.0)
        {
            m_net_time_offset_ms += err;
            renderTime = targetRenderTime;
        }
        else
        {
            m_net_time_offset_ms += err * 0.35;
            renderTime = localNowMs + m_net_time_offset_ms;
        }

        if (renderTime <= firstT)
        {
            idx = 0;
            tratio = 0.0f;
        }
        else if (renderTime >= lastT)
        {
            idx = m_net_snapshots.size() - 2;
            const double span = std::max(1.0, static_cast<double>(m_net_snapshots[idx + 1].sender_ms - m_net_snapshots[idx].sender_ms));
            tratio = static_cast<float>(Math::Clamp((renderTime - static_cast<double>(m_net_snapshots[idx].sender_ms)) / span, 0.0, 1.15));
        }
        else
        {
            for (size_t i = 0; i + 1 < m_net_snapshots.size(); ++i)
            {
                if (static_cast<double>(m_net_snapshots[i + 1].sender_ms) >= renderTime)
                {
                    idx = i;
                    const double span = std::max(1.0, static_cast<double>(m_net_snapshots[i + 1].sender_ms - m_net_snapshots[i].sender_ms));
                    tratio = static_cast<float>((renderTime - static_cast<double>(m_net_snapshots[i].sender_ms)) / span);
                    break;
                }
            }
        }
        if (idx > 2)
        {
            m_net_snapshots.erase(m_net_snapshots.begin(), m_net_snapshots.begin() + (idx - 1));
            idx = 1;
        }
    }

    const NetSnapshot& s1 = m_net_snapshots[idx];
    const NetSnapshot& s2 = (idx + 1 < m_net_snapshots.size()) ? m_net_snapshots[idx + 1] : s1;
    const double segDtSec = std::max(0.01, static_cast<double>(s2.sender_ms - s1.sender_ms) * 0.001);

    if (!s1.is_proxy && !s2.is_proxy &&
        s1.node_pos.size() == m_net_non_tyre_nodes.size() &&
        s2.node_pos.size() == m_net_non_tyre_nodes.size())
    {
        const size_t nBody = m_net_non_tyre_nodes.size();
        // Clamp per-node shape interpolation strictly to [0, 1] so float16 quantization
        // NEVER extrapolates individual nodes outward into stretched spikes on high-ping peers!
        const float tShape = Math::Clamp(tratio, 0.0f, 1.0f);

        // Compute ONE clean rigid chassis velocity for StepPhysics() continuous 2000 Hz advancement
        // and accurate inter-actor impact speed — eliminates per-node float16 velocity jitter!
        Vector3 bodyVel = (s2.center_pos - s1.center_pos) * static_cast<float>(1.0 / segDtSec);
        const float bvSq = bodyVel.squaredLength();
        if (bvSq < 0.04f) // < 0.2 m/s parked noise floor -> zero drift
            bodyVel = Vector3::ZERO;
        else if (bvSq > 5625.0f) // Clamp to 75 m/s
            bodyVel *= (75.0f / std::sqrt(bvSq));

        // When packets are slightly delayed (tratio > 1.0), translate the whole chassis rigidly
        // by at most 55 ms along bodyVel without ever distorting individual nodes.
        const float extraLeadSec = (tratio > 1.0f)
            ? std::min(0.055f, (tratio - 1.0f) * static_cast<float>(segDtSec))
            : 0.0f;
        const Vector3 rigidLead = bodyVel * extraLeadSec;

        for (size_t i = 0; i < nBody; ++i)
        {
            node_t& nd = ar_nodes[m_net_non_tyre_nodes[i]];
            const Vector3& p1 = s1.node_pos[i];
            const Vector3& p2 = s2.node_pos[i];
            nd.AbsPosition = p1 + (p2 - p1) * tShape + rigidLead;
            nd.RelPosition = nd.AbsPosition - ar_origin;
            nd.Velocity = bodyVel;
            if ((i >> 3) < s2.damaged_bits.size())
                nd.nd_damaged = ((s2.damaged_bits[i >> 3] & (1u << (i & 7))) != 0);
        }

        for (int w = 0; w < ar_num_wheels; ++w)
        {
            wheel_t& wh = ar_wheels[w];
            if (!wh.wh_axis_node_0 || !wh.wh_axis_node_1 || wh.wh_num_nodes < 2) continue;
            float rp = (w < static_cast<int>(s1.wheel_rp.size()) && w < static_cast<int>(s2.wheel_rp.size()))
                ? (s1.wheel_rp[w] + tratio * (s2.wheel_rp[w] - s1.wheel_rp[w]))
                : 0.0f;
            wh.wh_net_rp = rp;
            Vector3 axis = wh.wh_axis_node_1->AbsPosition - wh.wh_axis_node_0->AbsPosition;
            if (axis.squaredLength() < 1e-8f) continue;
            axis /= std::sqrt(axis.squaredLength());

            Vector3 ref = (wh.wh_near_attach_node != nullptr)
                ? (wh.wh_near_attach_node->AbsPosition - wh.wh_axis_node_0->AbsPosition)
                : Vector3::UNIT_Y;
            Vector3 ortho = ref - axis * ref.dotProduct(axis);
            if (ortho.squaredLength() < 1e-8f)
                ortho = (std::fabs(axis.y) < 0.9f) ? Vector3::UNIT_Y : Vector3::UNIT_X;
            Vector3 ray = ortho.crossProduct(axis);
            if (ray.squaredLength() < 1e-8f) continue;
            ray = (ray / std::sqrt(ray.squaredLength())) * wh.wh_radius;

            const int numRays = wh.wh_num_nodes / 2;
            const float drp = 6.28318530718f / static_cast<float>(std::max(1, numRays));
            const Vector3& ax0 = wh.wh_axis_node_0->AbsPosition;
            const Vector3& ax1 = wh.wh_axis_node_1->AbsPosition;
            const Vector3& vel0 = wh.wh_axis_node_0->Velocity;
            for (int j = 0; j < numRays; ++j)
            {
                const Vector3 uray = Quaternion(Radian(rp - drp * static_cast<float>(j)), axis) * ray;
                node_t* nOut = wh.wh_nodes[j * 2 + 0];
                node_t* nIn = wh.wh_nodes[j * 2 + 1];
                nOut->AbsPosition = ax0 + uray;
                nOut->RelPosition = nOut->AbsPosition - ar_origin;
                nOut->Velocity = vel0;
                nIn->AbsPosition = ax1 + uray;
                nIn->RelPosition = nIn->AbsPosition - ar_origin;
                nIn->Velocity = vel0;
                if (wh.wh_num_rim_nodes == wh.wh_num_nodes && wh.wh_rim_nodes[j * 2 + 0] && wh.wh_rim_nodes[j * 2 + 1])
                {
                    const float rimScale = (wh.wh_radius > 1e-4f && wh.wh_rim_radius > 1e-4f) ? (wh.wh_rim_radius / wh.wh_radius) : 0.6f;
                    const Vector3 rray = uray * rimScale;
                    node_t* rOut = wh.wh_rim_nodes[j * 2 + 0];
                    node_t* rIn = wh.wh_rim_nodes[j * 2 + 1];
                    rOut->AbsPosition = ax0 + rray;
                    rOut->RelPosition = rOut->AbsPosition - ar_origin;
                    rOut->Velocity = vel0;
                    rIn->AbsPosition = ax1 + rray;
                    rIn->RelPosition = rIn->AbsPosition - ar_origin;
                    rIn->Velocity = vel0;
                }
            }
        }
    }
    else
    {
        if (!m_net_rest_basis_ready) BuildNetworkNodeTable();
        const Vector3 ctr = s1.center_pos + (s2.center_pos - s1.center_pos) * tratio;
        const Vector3 vel = (s2.center_pos - s1.center_pos) * static_cast<float>(1.0 / segDtSec);
        const Vector3 fwd = s1.forward_dir + (s2.forward_dir - s1.forward_dir) * Math::Clamp(tratio, 0.0f, 1.0f);
        const Vector3 up = s1.up_dir + (s2.up_dir - s1.up_dir) * Math::Clamp(tratio, 0.0f, 1.0f);
        const Matrix3 tb = BuildOrthonormalFrame(fwd, up);
        const Matrix3& rb = m_net_rest_inv_basis;
        Matrix3 rot;
        for (int r = 0; r < 3; ++r)
            for (int c = 0; c < 3; ++c)
                rot.m[r][c] = tb.m[r][0] * rb.m[0][c] + tb.m[r][1] * rb.m[1][c] + tb.m[r][2] * rb.m[2][c];

        for (int i = 0; i < ar_num_nodes; ++i)
        {
            if (i >= static_cast<int>(ar_initial_node_positions.size())) break;
            ar_nodes[i].AbsPosition = ctr + rot * (ar_initial_node_positions[i] - m_net_rest_center);
            ar_nodes[i].RelPosition = ar_nodes[i].AbsPosition - ar_origin;
            ar_nodes[i].Velocity = vel;
        }
        m_net_proxy_wheel_angle += s2.wheel_speed * static_cast<float>(frameDtSec) * 3.0f;
        for (int w = 0; w < ar_num_wheels; ++w)
            ar_wheels[w].wh_net_rp = m_net_proxy_wheel_angle;
    }

    ApplyNetworkWheelsAndState(s1, s2, tratio, frameDtSec);
    UpdateBoundingBoxes();
    CalculateAveragePosition();
}

void Actor::CalcTriggersAndAnimators()
{
    // 1. Evaluate RoR triggers (authentic upstream Actor::CalcTriggers boundary semantics!)
    //    shortbound = contraction delta fraction (fires when curLen - restLen < -contractionLimit * restLen)
    //    longbound  = expansion delta fraction   (fires when curLen - restLen >  expansionLimit  * restLen)
    for (auto& tr : ar_triggers)
    {
        if (tr.hookToggle || tr.blocker || tr.autoLock || tr.engineTrigger)
            continue;
        if (tr.nodeA < 0 || tr.nodeA >= ar_num_nodes || tr.nodeB < 0 || tr.nodeB >= ar_num_nodes)
            continue;
        if (tr.nodeA >= static_cast<int>(ar_initial_node_positions.size()) ||
            tr.nodeB >= static_cast<int>(ar_initial_node_positions.size()))
            continue;
        const float restLen = (ar_initial_node_positions[tr.nodeA] - ar_initial_node_positions[tr.nodeB]).length();
        if (restLen < 1e-4f) continue;
        const float curLen = (ar_nodes[tr.nodeA].RelPosition - ar_nodes[tr.nodeB].RelPosition).length();
        const float diffToL = curLen - restLen;

        // Upstream RoR: difftoBeamL > longbound * L (past expansion) or difftoBeamL < -shortbound * L (past contraction)
        // Small 0.002 tolerance on expansion ensures command-driven triggers whose beam maxes right at (1+longbound) still fire when commanded.
        const bool longHit  = (tr.expansionLimit > 0.0f) && (diffToL > (tr.expansionLimit - 0.002f) * restLen);
        const bool shortHit = (!longHit) && (tr.contractionLimit > 0.0f) && (diffToL < -tr.contractionLimit * restLen);
        tr.triggered = (shortHit || longHit);
        if (shortHit && tr.shortBoundKey >= 1 && tr.shortBoundKey <= MAX_COMMANDS)
            ar_command_key[tr.shortBoundKey].triggerInputValue = 1.0f;
        if (longHit && tr.longBoundKey >= 1 && tr.longBoundKey <= MAX_COMMANDS)
            ar_command_key[tr.longBoundKey].triggerInputValue = 1.0f;
    }

    // 2. Evaluate RoR animators (telemetry-driven actuator beams)
    for (auto& ad : ar_animators)
    {
        if (ad.beamIndex < 0 || ad.beamIndex >= ar_num_beams) continue;
        beam_t& b = ar_beams[ad.beamIndex];
        if (b.bm_disabled || b.bm_broken || ad.refLength < 1e-4f) continue;

        float val = 0.0f;
        if (ad.source == "throttle")
            val = ar_engine ? ar_engine->getAcc() : 0.0f;
        else if (ad.source == "brake")
            val = ar_brake;
        else if (ad.source == "steering")
            val = ar_hydro_dir_state;
        else if (ad.source == "speedo" || ad.source == "wheelspeed" || ad.source == "airspeed")
            val = std::fabs(ar_wheel_speed);
        else if (ad.source == "rpm")
            val = ar_engine ? (ar_engine->getRPM() / std::max(1000.0f, ar_engine->getShiftUpRPM())) : 0.0f;
        else if (ad.source == "clutch")
            val = ar_engine ? ar_engine->getClutch() : 0.0f;
        else if (ad.source == "gear")
            val = ar_engine ? static_cast<float>(ar_engine->getGear()) : 0.0f;
        else if (ad.source == "lights")
            val = ar_headlights_on ? 1.0f : 0.0f;
        else if (ad.source == "turbopsi")
            val = ar_engine ? Math::Clamp(ar_engine->getAcc() * (ar_engine->getRPM() / std::max(1000.0f, ar_engine->getShiftUpRPM())), 0.0f, 1.0f) : 0.0f;

        const float span = std::max(1e-4f, ad.upperLimit - ad.lowerLimit);
        const float norm = Math::Clamp((val - ad.lowerLimit) / span, 0.0f, 1.0f);
        const float targetRatio = ad.shortLimit + norm * (ad.longLimit - ad.shortLimit);
        const float targetL = ad.refLength * Math::Clamp(targetRatio, 0.05f, 4.0f);
        const float maxStep = std::max(0.0005f, std::fabs(ad.rate) * m_step_dt * ad.refLength);
        const float diff = targetL - b.L;
        if (std::fabs(diff) <= maxStep) b.L = targetL;
        else b.L += (diff > 0.0f ? maxStep : -maxStep);
    }
}

void Actor::RecordLocalScrape(NodeNum_t nodeIdx, const Vector3& worldPos, const Vector3& worldVel, float intensity, float radius)
{
    if (intensity <= 1e-4f)
        return;
    // Coalesce stamps by nodeIdx (or within 10cm fallback) so 2000 Hz contacts stay O(1) and NEVER miss due to motion!
    constexpr float MERGE_SQ = 0.10f * 0.10f;
    for (auto& st : m_pending_scrapes)
    {
        const bool sameNode = (nodeIdx != NODENUM_INVALID && st.nodeIdx == nodeIdx);
        if (sameNode || (nodeIdx == NODENUM_INVALID && st.worldPos.squaredDistance(worldPos) < MERGE_SQ))
        {
            st.intensity = std::min(1.0f, st.intensity + intensity);
            st.radius = std::max(st.radius, radius);
            st.worldPos = worldPos;
            st.worldVel = st.worldVel * 0.65f + worldVel * 0.35f;
            return;
        }
    }
    if (m_pending_scrapes.size() < 128)
    {
        ScrapeStamp st;
        st.nodeIdx = nodeIdx;
        st.worldPos = worldPos;
        st.worldVel = worldVel;
        st.radius = Math::Clamp(radius, 0.20f, 0.42f);
        st.intensity = Math::Clamp(intensity, 0.0f, 1.0f);
        m_pending_scrapes.push_back(st);
    }
}

void Actor::UpdateSurfaceScratches(float dtUpdate)
{
    if (ar_state != ActorState::LOCAL_SIMULATED || ar_ongoing_reset || !ar_nodes || ar_num_nodes <= 0)
        return;
    dtUpdate = Math::Clamp(dtUpdate, 0.0f, 0.1f);
    const Vector3 fwd = GetDirection();
    const Vector3 up = GetUp();
    const Vector3 right = fwd.crossProduct(up).normalisedCopy();

    for (int i = 0; i < ar_num_nodes; ++i)
    {
        node_t& n = ar_nodes[i];
        if (n.nd_tyre_node || n.nd_rim_node || n.nd_cinecam_node)
            continue;

        // 1. Sliding abrasion against asphalt, walls, guardrails, rocks, or another vehicle
        if (n.nd_has_ground_contact || n.nd_has_mesh_contact)
        {
            const Vector3& slip = n.nd_last_collision_slip;
            const float slipLen = slip.length();
            if (slipLen > 0.75f)
            {
                const float forceMag = n.nd_last_collision_force.length();
                const float rate = (slipLen - 0.65f) * (0.12f + std::min(0.24f, forceMag * 0.000018f));
                const float add = Math::Clamp(rate * dtUpdate, 0.0f, 0.22f);
                if (add > 0.0005f)
                {
                    n.nd_scrape = std::min(1.0f, n.nd_scrape + add);
                    const float stampRad = Math::Clamp(0.24f + (slipLen - 1.0f) * 0.015f, 0.24f, 0.40f);
                    RecordLocalScrape(static_cast<NodeNum_t>(i), n.AbsPosition, slip, add * 1.35f, stampRad);
                    const float sf = slip.dotProduct(fwd);
                    const float su = slip.dotProduct(up);
                    const float sr = slip.dotProduct(right);
                    float dx = (std::fabs(sf) >= std::fabs(sr)) ? sf : sr;
                    float dy = su * 0.35f;
                    if (std::fabs(dx) < 0.20f) dx = (dx >= 0.0f ? 0.35f : -0.35f);
                    const float dl = std::sqrt(dx * dx + dy * dy);
                    if (dl > 0.05f)
                    {
                        dx /= dl; dy /= dl;
                        const float blend = Math::Clamp(add * 3.5f, 0.18f, 0.85f);
                        float nx = n.nd_scrape_dir_x * (1.0f - blend) + dx * blend;
                        float ny = n.nd_scrape_dir_y * (1.0f - blend) + dy * blend;
                        const float nl = std::sqrt(nx * nx + ny * ny);
                        if (nl > 0.05f) { n.nd_scrape_dir_x = nx / nl; n.nd_scrape_dir_y = ny / nl; }
                    }
                }
            }
        }
        // 2. Structural crumple folds chip & flake paint along real sheet-metal creases (~22cm radius)
        if (n.nd_damaged && n.nd_scrape < 0.56f)
        {
            const float creaseAdd = std::min(0.56f - n.nd_scrape, 0.42f * dtUpdate);
            n.nd_scrape += creaseAdd;
            if (creaseAdd > 0.002f)
                RecordLocalScrape(static_cast<NodeNum_t>(i), n.AbsPosition, fwd, creaseAdd * 1.05f, 0.22f);
        }
    }
}

void Actor::SetTyrePressure(float psi)
{
    ar_tyre_pressure = Math::Clamp(psi, 10.0f, 100.0f);
    for (size_t w = 0; w < ar_wheel_pressure.size(); ++w)
    {
        if (w < ar_wheel_punctured.size() && !ar_wheel_punctured[w])
            ar_wheel_pressure[w] = ar_tyre_pressure;
    }
    const bool isHeavyTruck = (ar_engine && ar_engine->getEngineType() == 't') || (ar_total_mass > 4800.0f);
    const float refPsi = isHeavyTruck ? 75.0f : 34.0f;

    if (!m_wheel_tyre_beams.empty())
    {
        for (const auto& ref : m_wheel_tyre_beams)
        {
            if (ref.beamIdx < 0 || ref.beamIdx >= ar_num_beams) continue;
            beam_t& b = ar_beams[ref.beamIdx];
            if (!b.p1 || !b.p2 || b.bm_broken) continue;
            const int wi = ref.wheelIdx;
            const float wPsi = (wi >= 0 && wi < static_cast<int>(ar_wheel_pressure.size())) ? ar_wheel_pressure[static_cast<size_t>(wi)] : ar_tyre_pressure;
            const float defl = (wi >= 0 && wi < static_cast<int>(ar_wheel_deflation.size())) ? ar_wheel_deflation[static_cast<size_t>(wi)] : 0.0f;
            const bool shredded = (wi >= 0 && wi < static_cast<int>(ar_wheel_shredded.size())) ? ar_wheel_shredded[static_cast<size_t>(wi)] : false;
            const bool dualRing = (wi >= 0 && wi < ar_num_wheels && ar_wheels[wi].wh_num_rim_nodes > 0);
            const float ratio = Math::Clamp(wPsi / refPsi, 0.25f, 2.2f);
            float kScale = Math::Clamp(0.38f + 0.62f * ratio, 0.32f, 1.60f);
            float dScale = 1.0f;
            // Intact wheel pressure gently expands/compresses ALL tyre beams consistently around nominal radius
            float targetL = ref.baseL * (ref.isRadial ? Math::Clamp(0.955f + 0.045f * ratio, 0.945f, 1.028f) : 1.0f);
            if (defl > 0.001f || shredded)
            {
                // Always interpolate beam rest-length gradually via ar_wheel_deflation (never a 1-step explosive snap
                // that can catapult the rear wheel into the truck bed and launch the vehicle airborne!)
                const float effDefl = Math::Clamp(defl, 0.0f, 1.0f);
                const float geomTarget = (ref.rimTargetL > 0.005f) ? ref.rimTargetL : (ref.baseL * 0.72f);
                targetL = targetL * (1.0f - effDefl) + geomTarget * effDefl;
                if (shredded)
                {
                    // Bare metal rim rolling directly on concrete: keep dual-ring carcass moderately taut (>=0.28)
                    // so loose outer tyre nodes never flail/explode outward into stretched polygon spikes!
                    kScale = dualRing ? 0.28f : 0.92f;
                    dScale = dualRing ? 0.65f : 0.72f;
                }
                else if (dualRing)
                {
                    // Dual-ring flat tyre: soft sidewall & limp tread collapse cleanly onto inner steel rim
                    kScale = kScale * (1.0f - effDefl) + (ref.isRadial ? 0.08f : 0.14f) * effDefl;
                    dScale = 1.0f * (1.0f - effDefl) + 0.38f * effDefl;
                }
                else
                {
                    // Single-ring flat tyre: drops full sidewall height onto rim_radius with soft squishy flat-rubber compliance
                    kScale = kScale * (1.0f - effDefl) + (ref.isRadial ? 0.34f : 0.48f) * effDefl;
                    dScale = 1.0f * (1.0f - effDefl) + 0.45f * effDefl;
                }
            }
            const float minMass = std::max(1.0f, std::min(b.p1->mass, b.p2->mass));
            const float maxSafeK = std::max(ref.baseK, 0.085f * minMass / (PHYSICS_DT * PHYSICS_DT));
            b.k = std::min(ref.baseK * kScale, maxSafeK);
            b.d = ref.baseD * dScale;
            b.L = std::max(0.01f, targetL);
            b.refL = b.L;
        }
        return;
    }
    const float scale = 0.45f + 0.55f * (ar_tyre_pressure / 50.0f);
    for (const auto& kv : m_wheel_beam_base_k)
    {
        const int bi = kv.first;
        if (bi < 0 || bi >= ar_num_beams) continue;
        beam_t& b = ar_beams[bi];
        if (!b.p1 || !b.p2) continue;
        const float minMass = std::max(1.0f, std::min(b.p1->mass, b.p2->mass));
        const float maxSafeK = 0.085f * minMass / (PHYSICS_DT * PHYSICS_DT);
        b.k = std::min(kv.second * scale, maxSafeK);
    }
}

void Actor::AdjustTyrePressure(float deltaPsi)
{
    SetTyrePressure(ar_tyre_pressure + deltaPsi);
}

bool Actor::PunctureWheel(int wheelIdx)
{
    if (ar_num_wheels <= 0) return false;
    if (static_cast<int>(ar_wheel_punctured.size()) < ar_num_wheels)
    {
        ar_wheel_pressure.assign(static_cast<size_t>(ar_num_wheels), ar_tyre_pressure);
        ar_wheel_punctured.assign(static_cast<size_t>(ar_num_wheels), false);
        ar_wheel_shredded.assign(static_cast<size_t>(ar_num_wheels), false);
        ar_wheel_deflation.assign(static_cast<size_t>(ar_num_wheels), 0.0f);
        ar_wheel_heat_timer.assign(static_cast<size_t>(ar_num_wheels), 0.0f);
        ar_wheel_flat_run_timer.assign(static_cast<size_t>(ar_num_wheels), 0.0f);
    }
    if (wheelIdx < 0 || wheelIdx >= ar_num_wheels)
    {
        for (int w = 0; w < ar_num_wheels; ++w)
        {
            if (!ar_wheel_punctured[static_cast<size_t>(w)]) { wheelIdx = w; break; }
        }
        if (wheelIdx < 0 || wheelIdx >= ar_num_wheels) return false;
    }
    const size_t wi = static_cast<size_t>(wheelIdx);
    if (ar_wheel_punctured[wi]) return false;
    ar_wheel_punctured[wi] = true;
    ar_wheel_pressure[wi] = 0.0f;
    ar_wheel_deflation[wi] = std::max(ar_wheel_deflation[wi], 0.50f);
    ar_puncture_event_count++;
    ar_last_punctured_wheel = wheelIdx;
    // Lower flat tyre grip slightly so the vehicle pulls & squirms noticeably toward the flat side
    const wheel_t& wh = ar_wheels[wheelIdx];
    const float baseFric = (wi < ar_wheel_base_friction.size()) ? ar_wheel_base_friction[wi] : 1.0f;
    for (int k = 0; k < wh.wh_num_nodes; ++k)
        if (wh.wh_nodes[k]) wh.wh_nodes[k]->friction_coef = baseFric * 0.72f;
    SetTyrePressure(ar_tyre_pressure);
    return true;
}

bool Actor::ShredWheel(int wheelIdx)
{
    if (ar_num_wheels <= 0) return false;
    if (static_cast<int>(ar_wheel_shredded.size()) < ar_num_wheels)
    {
        ar_wheel_pressure.assign(static_cast<size_t>(ar_num_wheels), ar_tyre_pressure);
        ar_wheel_punctured.assign(static_cast<size_t>(ar_num_wheels), false);
        ar_wheel_shredded.assign(static_cast<size_t>(ar_num_wheels), false);
        ar_wheel_deflation.assign(static_cast<size_t>(ar_num_wheels), 0.0f);
        ar_wheel_heat_timer.assign(static_cast<size_t>(ar_num_wheels), 0.0f);
        ar_wheel_flat_run_timer.assign(static_cast<size_t>(ar_num_wheels), 0.0f);
    }
    if (wheelIdx < 0 || wheelIdx >= ar_num_wheels)
    {
        for (int w = 0; w < ar_num_wheels; ++w)
        {
            if (!ar_wheel_shredded[static_cast<size_t>(w)]) { wheelIdx = w; break; }
        }
        if (wheelIdx < 0 || wheelIdx >= ar_num_wheels) return false;
    }
    const size_t wi = static_cast<size_t>(wheelIdx);
    if (ar_wheel_shredded[wi]) return false;
    if (!ar_wheel_punctured[wi])
    {
        ar_wheel_punctured[wi] = true;
        ar_puncture_event_count++;
    }
    ar_wheel_shredded[wi] = true;
    ar_wheel_pressure[wi] = 0.0f;
    // Start at >= 0.42 deflation and collapse smoothly over ~0.14s (zero explosive 1-frame beam-snap launch!)
    ar_wheel_deflation[wi] = std::max(ar_wheel_deflation[wi], 0.42f);
    ar_last_punctured_wheel = wheelIdx;

    // Expose bare metal rim physically: drop grip to steel-on-asphalt (0.42); on dual-ring wheels disable outer rubber ground contact so inner steel rim rolls directly!
    const wheel_t& wh = ar_wheels[wheelIdx];
    const bool dualRing = (wh.wh_num_rim_nodes > 0);
    for (int k = 0; k < wh.wh_num_nodes; ++k)
    {
        if (!wh.wh_nodes[k]) continue;
        wh.wh_nodes[k]->friction_coef = 0.42f;
        if (dualRing)
            wh.wh_nodes[k]->nd_no_ground_contact = true;
    }
    for (int k = 0; k < wh.wh_num_rim_nodes; ++k)
    {
        if (wh.wh_rim_nodes[k])
            wh.wh_rim_nodes[k]->friction_coef = 0.42f;
    }
    SetTyrePressure(ar_tyre_pressure);
    return true;
}

bool Actor::IsWheelShredded(int wheelIdx) const
{
    if (wheelIdx < 0 || wheelIdx >= static_cast<int>(ar_wheel_shredded.size())) return false;
    return ar_wheel_shredded[static_cast<size_t>(wheelIdx)];
}

int Actor::GetShreddedWheelCount() const
{
    int cnt = 0;
    for (bool s : ar_wheel_shredded)
        if (s) ++cnt;
    return cnt;
}

void Actor::RepairTyres()
{
    const bool isHeavyTruck = (ar_engine && ar_engine->getEngineType() == 't') || (ar_total_mass > 4800.0f);
    const float defPsi = isHeavyTruck ? 75.0f : 34.0f;
    if (ar_tyre_pressure < 15.0f) ar_tyre_pressure = defPsi;
    ar_wheel_pressure.assign(static_cast<size_t>(std::max(0, ar_num_wheels)), ar_tyre_pressure);
    ar_wheel_punctured.assign(static_cast<size_t>(std::max(0, ar_num_wheels)), false);
    ar_wheel_shredded.assign(static_cast<size_t>(std::max(0, ar_num_wheels)), false);
    ar_wheel_deflation.assign(static_cast<size_t>(std::max(0, ar_num_wheels)), 0.0f);
    ar_wheel_heat_timer.assign(static_cast<size_t>(std::max(0, ar_num_wheels)), 0.0f);
    ar_wheel_flat_run_timer.assign(static_cast<size_t>(std::max(0, ar_num_wheels)), 0.0f);
    ar_puncture_event_count = 0;
    ar_last_punctured_wheel = -1;
    // Restore original rubber grip, re-enable tyre node ground contact & repair broken tyre beams
    for (int w = 0; w < ar_num_wheels; ++w)
    {
        const wheel_t& wh = ar_wheels[w];
        const float baseFric = (static_cast<size_t>(w) < ar_wheel_base_friction.size()) ? ar_wheel_base_friction[static_cast<size_t>(w)] : 1.0f;
        for (int k = 0; k < wh.wh_num_nodes; ++k)
        {
            if (!wh.wh_nodes[k]) continue;
            wh.wh_nodes[k]->friction_coef = baseFric;
            wh.wh_nodes[k]->nd_no_ground_contact = false;
        }
    }
    for (const auto& ref : m_wheel_tyre_beams)
    {
        if (ref.beamIdx >= 0 && ref.beamIdx < ar_num_beams)
        {
            beam_t& b = ar_beams[ref.beamIdx];
            if (b.bm_broken)
            {
                b.bm_broken = false;
                b.bm_disabled = false;
            }
        }
    }
    SetTyrePressure(ar_tyre_pressure);
}

int Actor::GetPuncturedWheelCount() const
{
    int cnt = 0;
    for (bool p : ar_wheel_punctured)
        if (p) ++cnt;
    return cnt;
}

void Actor::UpdateTyrePressureAndPunctures(float dtUpdate)
{
    if (ar_state != ActorState::LOCAL_SIMULATED || ar_ongoing_reset || ar_exploded || ar_num_wheels <= 0 || m_wheel_tyre_beams.empty())
        return;
    dtUpdate = Math::Clamp(dtUpdate, 0.0f, 0.1f);
    if (static_cast<int>(ar_wheel_punctured.size()) < ar_num_wheels || static_cast<int>(ar_wheel_shredded.size()) < ar_num_wheels)
        RepairTyres();

    const float speedMs = GetSpeedMs();
    const bool isHeavyTruck = (ar_engine && ar_engine->getEngineType() == 't') || (ar_total_mass > 4800.0f);
    const float refPsi = isHeavyTruck ? 75.0f : 34.0f;
    bool needsBeamRefresh = false;

    // 1. Detect genuine severe sidewall pinch-flats, multi-beam tyre failure, overinflation blowouts & fire blowouts
    //    (Calibrated so stock-pressure pickups & semi trucks easily survive curbs < half-wheel at 50-70 km/h and 1.5m+ ramp jumps!)
    std::vector<int> brokenBeams(static_cast<size_t>(ar_num_wheels), 0);
    for (const auto& ref : m_wheel_tyre_beams)
    {
        if (ref.beamIdx < 0 || ref.beamIdx >= ar_num_beams || ref.wheelIdx < 0 || ref.wheelIdx >= ar_num_wheels) continue;
        if (ar_beams[ref.beamIdx].bm_broken)
            brokenBeams[static_cast<size_t>(ref.wheelIdx)]++;
    }

    for (int w = 0; w < ar_num_wheels; ++w)
    {
        const size_t wi = static_cast<size_t>(w);
        const wheel_t& wh = ar_wheels[w];
        if (wh.wh_is_detached || !wh.wh_axis_node_0 || !wh.wh_axis_node_1)
            continue;

        // Measure true geometric sidewall crush directly from tread nodes to wheel axis (immune to dual-ring short sidewall beam length!)
        // Require >= 2 tread nodes crushed simultaneously so a single glitching node NEVER blows a healthy tyre!
        float top1Crush = 0.0f, top2Crush = 0.0f;
        const Vector3 a0 = wh.wh_axis_node_0->RelPosition;
        Vector3 ax = wh.wh_axis_node_1->RelPosition - a0;
        const float axLen = ax.normalise();
        const float rawRimR = (wh.wh_rim_radius > 0.04f && wh.wh_rim_radius < wh.wh_radius * 0.92f)
            ? wh.wh_rim_radius : (wh.wh_radius * 0.62f);
        const float sidewallH = std::max(0.08f, wh.wh_radius - rawRimR);
        if (axLen > 0.04f && wh.wh_radius > 0.14f)
        {
            for (int k = 0; k < wh.wh_num_nodes; ++k)
            {
                const node_t* nd = wh.wh_nodes[k];
                if (!nd) continue;
                const Vector3 rel = nd->RelPosition - a0;
                const Vector3 radVec = rel - ax * rel.dotProduct(ax);
                const float rNow = radVec.length();
                const float crush = (wh.wh_radius - rNow) / sidewallH; // 0.0 = round, 1.0 = crushed completely flat to rim metal!
                if (crush > top1Crush)
                {
                    top2Crush = top1Crush;
                    top1Crush = crush;
                }
                else if (crush > top2Crush)
                {
                    top2Crush = crush;
                }
            }
        }
        const float effSidewallCrush = top2Crush;

        if (!ar_wheel_punctured[wi])
        {
            const float psi = ar_wheel_pressure[wi];
            const float psiRatio = Math::Clamp(psi / refPsi, 0.25f, 3.0f);
            // Pressure-dependent durability curve (relative to each vehicle's nominal PSI — 34 PSI cars/pickups, 75 PSI semis!):
            //  - Stock pressure (0.80..1.25x): highest resilience — survives 50-70 km/h curb hits & 1.5-2m ramp jumps cleanly!
            //  - Underinflated (< 0.70x): softer compliance on small bumps, slightly easier rim pinch-flat on brutal high-speed slams
            //  - Overinflated (> 1.35x, e.g. 65-100 PSI on a car/pickup): taut/brittle casing blows noticeably easier on hard impacts!
            float crushThresh = 0.92f;
            float minBurstSpeedMs = 18.5f; // ~67 km/h at stock pressure
            if (psiRatio > 1.35f)
            {
                const float over = psiRatio - 1.35f;
                crushThresh = Math::Clamp(0.92f - over * 0.24f, 0.56f, 0.92f);
                minBurstSpeedMs = Math::Clamp(18.5f - over * 5.0f, 11.0f, 18.5f);
            }
            else if (psiRatio < 0.70f)
            {
                const float under = 0.70f - psiRatio;
                crushThresh = Math::Clamp(0.92f - under * 0.18f, 0.80f, 0.92f);
            }

            const bool structuralRip = (brokenBeams[wi] >= 3);
            const bool severePinch = (speedMs > minBurstSpeedMs && effSidewallCrush > crushThresh);
            bool fireBlew = false;
            if (ar_fire_intensity > 0.50f)
            {
                ar_wheel_heat_timer[wi] += dtUpdate * ar_fire_intensity;
                if (ar_wheel_heat_timer[wi] > 3.0f) fireBlew = true;
            }

            if (structuralRip || fireBlew || (severePinch && (effSidewallCrush > crushThresh + 0.18f || speedMs > 28.0f)))
            {
                ShredWheel(w);
                needsBeamRefresh = true;
            }
            else if (severePinch)
            {
                PunctureWheel(w);
                needsBeamRefresh = true;
            }
        }
        else
        {
            if (ar_wheel_deflation[wi] < 1.0f)
            {
                const float rate = ar_wheel_shredded[wi] ? 4.5f : 2.2f;
                ar_wheel_deflation[wi] = std::min(1.0f, ar_wheel_deflation[wi] + dtUpdate * rate);
                needsBeamRefresh = true;
            }
            // Driving fast (>30 km/h) on a flat tyre tears the carcass off the rim after ~2.2s!
            if (!ar_wheel_shredded[wi] && (brokenBeams[wi] >= 3 || speedMs > 8.5f))
            {
                ar_wheel_flat_run_timer[wi] += (brokenBeams[wi] >= 3) ? 3.0f : (dtUpdate * (speedMs / 10.0f));
                if (ar_wheel_flat_run_timer[wi] > 2.2f)
                {
                    ShredWheel(w);
                    needsBeamRefresh = true;
                }
            }
            // Rolling fast on a flat/bare rim throws realistic rim-scrape sparks!
            if ((ar_wheel_shredded[wi] || ar_wheel_deflation[wi] > 0.80f) && speedMs > 6.5f && ar_spark_events.size() < 16)
            {
                if (wh.wh_axis_node_0 && wh.wh_axis_node_1)
                {
                    Vector3 rimPos = 0.5f * (wh.wh_axis_node_0->AbsPosition + wh.wh_axis_node_1->AbsPosition);
                    rimPos.y -= std::max(0.12f, wh.wh_rim_radius * 0.90f);
                    SparkEvent sev;
                    sev.pos = rimPos;
                    sev.vel = -GetDirection() * speedMs * 0.4f + Vector3(0.0f, 1.5f, 0.0f);
                    sev.intensity = Math::Clamp(speedMs / (ar_wheel_shredded[wi] ? 18.0f : 25.0f), 0.30f, 1.0f);
                    ar_spark_events.push_back(sev);
                }
            }
        }
    }

    if (needsBeamRefresh)
        SetTyrePressure(ar_tyre_pressure);
}

void Actor::Refuel(float amountFrac)
{
    if (!ar_engine) return;
    ar_fuel_level = Math::Clamp(ar_fuel_level + std::max(0.0f, amountFrac), 0.0f, 1.0f);
    // If engine only stopped because tank ran dry (NOT mechanical seizure), allow immediate restart!
    if (ar_fuel_level > 0.01f && !ar_engine_seized && ar_engine_damage < 0.78f && ar_thermal_wear < 1.0f && ar_oil_seize_progress < 1.0f)
    {
        ar_engine->setEngineDestroyed(false);
        ar_engine->setDamagePowerScale(1.0f);
    }
}

int Actor::FindLandingLegCommandPair() const
{
    for (int i = 0; i < static_cast<int>(ar_command_pairs.size()); ++i)
    {
        std::string low = ar_command_pairs[static_cast<size_t>(i)].description;
        StringUtil::toLowerCase(low);
        if (low.find("leg") != std::string::npos || low.find("feet") != std::string::npos ||
            low.find("foot") != std::string::npos || low.find("support") != std::string::npos ||
            low.find("stand") != std::string::npos || low.find("jack") != std::string::npos ||
            low.find("landing") != std::string::npos)
        {
            return i;
        }
    }
    return -1;
}

bool Actor::SetLandingLegsExtended(bool extended)
{
    const int pairIdx = FindLandingLegCommandPair();
    if (pairIdx < 0 || pairIdx >= static_cast<int>(ar_command_pairs.size()))
        return false;
    const auto& cp = ar_command_pairs[static_cast<size_t>(pairIdx)];
    // Matches RoRWorld.cpp:1348: shortKey retracts landing gear (progress -> 0), longKey extends landing gear (progress -> 1)!
    const int targetKey = extended ? cp.longKey : cp.shortKey;
    const int otherKey = extended ? cp.shortKey : cp.longKey;
    if (otherKey >= 1 && otherKey <= MAX_COMMANDS)
    {
        ar_command_key[otherKey].playerInputValue = 0.0f;
        for (auto& cb : ar_command_key[otherKey].beams)
            if (cb.cmb_state) cb.cmb_state->auto_moving_mode = 0;
    }
    if (targetKey >= 1 && targetKey <= MAX_COMMANDS)
    {
        for (auto& cb : ar_command_key[targetKey].beams)
        {
            if (cb.cmb_state)
                cb.cmb_state->auto_moving_mode = static_cast<int8_t>(cb.cmb_is_contraction ? -2 : 2);
        }
    }
    return true;
}

bool Actor::AreLandingLegsExtended() const
{
    const int pairIdx = FindLandingLegCommandPair();
    if (pairIdx < 0 || pairIdx >= static_cast<int>(ar_command_pairs.size()))
        return false;
    return ComputeCommandPairProgress(ar_command_pairs[static_cast<size_t>(pairIdx)]) > 0.55f;
}

void Actor::ToggleCruiseControl()
{
    if (!ar_engine || !ar_engine->isRunning())
    {
        ar_cc_enabled = false;
        ar_cc_integral = 0.0f;
        return;
    }
    if (ar_cc_enabled)
    {
        ar_cc_enabled = false;
        ar_cc_integral = 0.0f;
        ar_engine->autoSetAcc(m_user_throttle);
    }
    else
    {
        const float curSpeed = std::max(GetSpeedMs(), std::fabs(ar_wheel_speed));
        ar_cc_target_speed_ms = Math::Clamp(std::max(curSpeed, 8.333f), 5.556f, 55.556f); // 20..200 km/h (default >= 30 km/h)
        ar_cc_integral = 0.0f;
        ar_cc_enabled = true;
    }
}

void Actor::SetCruiseControl(bool enabled, float targetSpeedMs)
{
    if (!enabled || !ar_engine || !ar_engine->isRunning())
    {
        ar_cc_enabled = false;
        ar_cc_integral = 0.0f;
        if (ar_engine) ar_engine->autoSetAcc(m_user_throttle);
        return;
    }
    const float curSpeed = std::max(GetSpeedMs(), std::fabs(ar_wheel_speed));
    if (targetSpeedMs > 0.5f)
        ar_cc_target_speed_ms = Math::Clamp(targetSpeedMs, 5.556f, 55.556f);
    else if (ar_cc_target_speed_ms < 5.556f)
        ar_cc_target_speed_ms = Math::Clamp(std::max(curSpeed, 8.333f), 5.556f, 55.556f);
    ar_cc_integral = 0.0f;
    ar_cc_enabled = true;
}

void Actor::AdjustCruiseSpeed(float deltaKmh)
{
    const float curKmh = ar_cc_target_speed_ms * 3.6f;
    ar_cc_target_speed_ms = Math::Clamp((curKmh + deltaKmh) / 3.6f, 5.556f, 55.556f);
}

bool Actor::RepairInPlaceStep(float dtSec)
{
    if (ar_num_nodes <= 0 || !ar_nodes || ar_num_beams <= 0 || !ar_beams)
        return false;

    const float alpha = Math::Clamp(dtSec * 4.0f, 0.02f, 0.45f);
    bool stillDamaged = false;

    // 1. Heal broken/deformed beams smoothly back toward initial lengths & strengths
    for (int i = 0; i < ar_num_beams; ++i)
    {
        beam_t& b = ar_beams[i];
        if (b.bm_broken || b.bm_disabled)
        {
            b.bm_broken = false;
            b.bm_disabled = false;
            stillDamaged = true;
        }
        if (i < static_cast<int>(ar_initial_beam_strengths.size()))
        {
            b.strength = ar_initial_beam_strengths[i];
            b.maxposstress = ar_initial_beam_maxposstress[i];
            b.maxnegstress = ar_initial_beam_maxnegstress[i];
            b.minmaxposnegstress = ar_initial_beam_minmaxstress[i];
        }
        if (i < static_cast<int>(ar_initial_beam_lengths.size()) &&
            b.bm_type == BEAM_NORMAL && b.bounded == NOSHOCK)
        {
            const float targetL = ar_initial_beam_lengths[i];
            const float diff = targetL - b.L;
            if (std::fabs(diff) > 0.0015f)
            {
                b.L += diff * alpha;
                if (std::fabs(targetL - b.L) > 0.002f) stillDamaged = true;
                else b.L = targetL;
            }
            else
            {
                b.L = targetL;
            }
            b.refL = targetL;
        }
        b.stress = 0.0f;
    }

    // 2. Smoothly pull badly displaced chassis nodes back toward the current chassis orientation
    if (ar_initial_node_positions.size() >= static_cast<size_t>(ar_num_nodes))
    {
        const Vector3 fwd = GetDirection();
        const Vector3 up = GetUp();
        Vector3 right = fwd.crossProduct(up);
        if (right.squaredLength() < 1e-4f) right = Vector3::UNIT_Z;
        else right.normalise();
        const Vector3 orthoUp = right.crossProduct(fwd).normalisedCopy();

        // Build rest-pose chassis frame from initial node positions
        Vector3 restFwd(-1.0f, 0.0f, 0.0f);
        if (ar_main_camera_node_pos >= 0 && ar_main_camera_node_pos < ar_num_nodes &&
            ar_main_camera_node_dir >= 0 && ar_main_camera_node_dir < ar_num_nodes)
        {
            Vector3 d = ar_initial_node_positions[ar_main_camera_node_pos] - ar_initial_node_positions[ar_main_camera_node_dir];
            if (d.squaredLength() > 1e-4f) restFwd = d.normalisedCopy();
        }
        Vector3 restUp = Vector3::UNIT_Y;
        Vector3 restRight = restFwd.crossProduct(restUp);
        if (restRight.squaredLength() < 1e-4f) restRight = Vector3::UNIT_Z;
        else restRight.normalise();
        restUp = restRight.crossProduct(restFwd).normalisedCopy();

        Vector3 curCtr = Vector3::ZERO;
        Vector3 restCtr = Vector3::ZERO;
        int restCnt = 0;
        for (int i = 0; i < ar_num_nodes; ++i)
        {
            if (ar_nodes[i].nd_tyre_node || ar_nodes[i].nd_cinecam_node) continue;
            curCtr += ar_nodes[i].AbsPosition;
            restCtr += ar_initial_node_positions[i];
            restCnt++;
        }
        if (restCnt > 0)
        {
            curCtr /= static_cast<float>(restCnt);
            restCtr /= static_cast<float>(restCnt);
        }
        else
        {
            curCtr = GetOrbitCenter();
        }

        for (int i = 0; i < ar_num_nodes; ++i)
        {
            node_t& n = ar_nodes[i];
            if (n.nd_damaged)
            {
                if (alpha >= 0.2f || !stillDamaged) n.nd_damaged = false;
                else stillDamaged = true;
            }
            if (n.nd_scrape > 0.0f)
            {
                n.nd_scrape = std::max(0.0f, n.nd_scrape - alpha * 1.6f);
                if (n.nd_scrape > 0.02f) stillDamaged = true;
            }
            if (n.nd_immovable) continue;
            const Vector3 rel = ar_initial_node_positions[i] - restCtr;
            const Vector3 idealWorld = curCtr + fwd * rel.dotProduct(restFwd)
                                              + right * rel.dotProduct(restRight)
                                              + orthoUp * rel.dotProduct(restUp);
            const Vector3 err = idealWorld - n.AbsPosition;
            if (err.squaredLength() > 0.0004f)
            {
                n.AbsPosition += err * (alpha * 0.65f);
                n.RelPosition = n.AbsPosition - ar_origin;
                n.Velocity *= 0.82f;
                if (err.squaredLength() > 0.0025f) stillDamaged = true;
            }
        }
    }

    for (int i = 0; i < ar_num_wheels; ++i)
        ar_wheels[i].wh_is_detached = false;
    for (auto& sn : ar_slidenodes)
        sn.broken = false;

    for (auto& fb : ar_flexbodies)
    {
        if (fb.DecayLocalizedScrapes(alpha * 1.6f))
            stillDamaged = true;
    }

    if (!stillDamaged)
    {
        RepairTyres();
        m_pending_scrapes.clear();
        for (int i = 0; i < ar_num_nodes; ++i)
            ar_nodes[i].nd_scrape = 0.0f;
        for (auto& fb : ar_flexbodies)
            fb.DecayLocalizedScrapes(1.0f);
        ar_engine_damage = 0.0f;
        ar_radiator_damage = 0.0f;
        ar_fuel_tank_damage = 0.0f;
        ar_oil_level = 1.0f;
        ar_coolant_level = 1.0f;
        ar_fuel_level = 1.0f;
        ar_engine_temp_c = s_thermal_cfg.normal_temp_c;
        ar_residual_heat = 0.0f;
        ar_coolant_pressure = 0.0f;
        ar_coolant_leak_flow = 0.0f;
        ar_thermal_wear = 0.0f;
        ar_oil_seize_progress = 0.0f;
        ar_oil_pressure_low = false;
        ar_engine_seized = false;
        ar_fire_intensity = 0.0f;
        ar_fire_risk = 0.0f;
        ar_fuel_tank_heat = 0.0f;
        ar_fire_timer = 0.0f;
        ar_fire_burn_rem = 0.0f;
        ar_fire_zone = 0;
        ar_exploded = false;
        if (ar_engine)
        {
            ar_engine->setDamagePowerScale(1.0f);
            ar_engine->setEngineDestroyed(false);
        }
    }
    else
    {
        ar_engine_damage *= (1.0f - alpha);
        ar_radiator_damage *= (1.0f - alpha);
        ar_fuel_tank_damage *= (1.0f - alpha);
        ar_oil_level = Math::Clamp(ar_oil_level + (1.0f - ar_oil_level) * alpha, 0.0f, 1.0f);
        ar_coolant_level = Math::Clamp(ar_coolant_level + (1.0f - ar_coolant_level) * alpha, 0.0f, 1.0f);
        ar_fuel_level = Math::Clamp(ar_fuel_level + (1.0f - ar_fuel_level) * alpha, 0.0f, 1.0f);
        ar_engine_temp_c += (s_thermal_cfg.normal_temp_c - ar_engine_temp_c) * alpha;
        ar_residual_heat *= (1.0f - alpha);
        ar_coolant_leak_flow *= (1.0f - alpha);
        ar_thermal_wear *= (1.0f - alpha);
        ar_oil_seize_progress *= (1.0f - alpha);
        ar_fire_intensity = std::max(0.0f, ar_fire_intensity - alpha * 1.5f);
        ar_fire_risk *= (1.0f - alpha);
        ar_fuel_tank_heat *= (1.0f - alpha);
        ar_fire_timer = 0.0f;
        ar_fire_burn_rem = 0.0f;
        if (ar_fire_intensity <= 0.01f) ar_fire_zone = 0;
        ar_exploded = false;
        ar_oil_pressure_low = (ar_oil_level < 0.28f) || (ar_engine_damage > 0.62f);
        if (ar_engine)
        {
            const bool stillDead = (ar_engine_damage >= 0.78f);
            if (!stillDead) ar_engine_seized = false;
            ar_engine->setEngineDestroyed(stillDead);
            float pScale = (ar_engine_damage > 0.25f)
                ? (1.0f - 0.58f * Math::Clamp((ar_engine_damage - 0.25f) / 0.53f, 0.0f, 1.0f))
                : 1.0f;
            ar_engine->setDamagePowerScale(pScale);
        }
    }

    m_rigid_dirty = true;
    UpdateBoundingBoxes();
    CalculateAveragePosition();
    return stillDamaged;
}

NodeNum_t Actor::FindNearestNodeTo(const Vector3& worldPos, float maxDist, bool excludeTyres) const
{
    if (ar_num_nodes <= 0 || !ar_nodes) return NODENUM_INVALID;
    NodeNum_t best = NODENUM_INVALID;
    float bestDistSq = maxDist * maxDist;
    for (int i = 0; i < ar_num_nodes; ++i)
    {
        if (ar_nodes[i].nd_cinecam_node) continue;
        if (excludeTyres && ar_nodes[i].nd_tyre_node) continue;
        const float dSq = (ar_nodes[i].AbsPosition - worldPos).squaredLength();
        if (dSq < bestDistSq)
        {
            bestDistSq = dSq;
            best = static_cast<NodeNum_t>(i);
        }
    }
    return best;
}

NodeNum_t Actor::FindFrontOrRearTowNode(bool rear) const
{
    if (ar_num_nodes <= 0 || !ar_nodes) return NODENUM_INVALID;
    const Vector3 ctr = GetOrbitCenter();
    const Vector3 fwd = GetDirection();
    const Vector3 targetDir = rear ? -fwd : fwd;

    // Measure structural beam strength & degree per node so tow ropes hook onto
    // main chassis frame rails (real tow eye) instead of weak detachable plastic bumpers!
    std::vector<int> beamDeg(static_cast<size_t>(ar_num_nodes), 0);
    std::vector<float> minBreak(static_cast<size_t>(ar_num_nodes), 1e12f);
    std::vector<float> sumBreak(static_cast<size_t>(ar_num_nodes), 0.0f);
    if (ar_beams && ar_num_beams > 0)
    {
        for (int bi = 0; bi < ar_num_beams; ++bi)
        {
            const beam_t& b = ar_beams[bi];
            if (b.bm_disabled || b.bm_broken || !b.p1 || !b.p2) continue;
            if (b.bm_type != BEAM_NORMAL) continue;
            const int i1 = b.p1->pos;
            const int i2 = b.p2->pos;
            if (i1 < 0 || i1 >= ar_num_nodes || i2 < 0 || i2 >= ar_num_nodes) continue;
            beamDeg[static_cast<size_t>(i1)]++;
            beamDeg[static_cast<size_t>(i2)]++;
            sumBreak[static_cast<size_t>(i1)] += b.strength;
            sumBreak[static_cast<size_t>(i2)] += b.strength;
            minBreak[static_cast<size_t>(i1)] = std::min(minBreak[static_cast<size_t>(i1)], b.strength);
            minBreak[static_cast<size_t>(i2)] = std::min(minBreak[static_cast<size_t>(i2)], b.strength);
        }
    }

    const std::vector<int> panelGroup = BuildNodePanelGroups(*this);
    auto pickBest = [&](bool requireMainChassis) -> NodeNum_t {
        NodeNum_t best = NODENUM_INVALID;
        float bestScore = -1e9f;
        for (int i = 0; i < ar_num_nodes; ++i)
        {
            if (ar_nodes[i].nd_tyre_node || ar_nodes[i].nd_cinecam_node) continue;
            const size_t si = static_cast<size_t>(i);
            if (requireMainChassis)
            {
                if (si < panelGroup.size() && panelGroup[si] != 1) continue;
                if (beamDeg[si] < 4) continue;
            }
            const Vector3 rel = ar_nodes[i].AbsPosition - ctr;
            const float along = rel.dotProduct(targetDir);
            if (requireMainChassis && along < 0.35f) continue;
            const float lateral = std::fabs(rel.crossProduct(targetDir).y);
            const float heightPenalty = std::fabs(rel.y) * 1.15f;
            const float avgStr = (beamDeg[si] > 0) ? (sumBreak[si] / static_cast<float>(beamDeg[si])) : 0.0f;
            // Favor sturdy structural frame nodes over fragile outer bumper tips
            const float structuralBonus = std::min(avgStr / 350000.0f, 1.2f) * 0.45f
                                        + std::min(ar_nodes[i].mass / 25.0f, 1.0f) * 0.25f;
            const float score = along - lateral * 0.95f - heightPenalty + structuralBonus;
            if (score > bestScore)
            {
                bestScore = score;
                best = static_cast<NodeNum_t>(i);
            }
        }
        return best;
    };

    NodeNum_t best = pickBest(true);
    if (best == NODENUM_INVALID)
        best = pickBest(false);
    return (best != NODENUM_INVALID) ? best : static_cast<NodeNum_t>(0);
}

// ============================================================================
// LITE 120 Hz Rigid-Body + Raycast Wheel + Drift + Zero-Bounce + Minimal Damage
// ============================================================================
namespace {
inline Matrix3 LiteQuatToMat(const Quaternion& q)
{
    const float xx = q.x * q.x, yy = q.y * q.y, zz = q.z * q.z;
    const float xy = q.x * q.y, xz = q.x * q.z, yz = q.y * q.z;
    const float wx = q.w * q.x, wy = q.w * q.y, wz = q.w * q.z;
    return Matrix3(
        1.f - 2.f * (yy + zz), 2.f * (xy - wz),       2.f * (xz + wy),
        2.f * (xy + wz),       1.f - 2.f * (xx + zz), 2.f * (yz - wx),
        2.f * (xz - wy),       2.f * (yz + wx),       1.f - 2.f * (xx + yy));
}

inline Vector3 LiteApplyInvInertiaWorld(const Matrix3& R, const Vector3& invI, const Vector3& vWorld)
{
    const Vector3 rx = R.GetColumn(0), ry = R.GetColumn(1), rz = R.GetColumn(2);
    const Vector3 vLoc(rx.dotProduct(vWorld), ry.dotProduct(vWorld), rz.dotProduct(vWorld));
    const Vector3 resLoc(vLoc.x * invI.x, vLoc.y * invI.y, vLoc.z * invI.z);
    return rx * resLoc.x + ry * resLoc.y + rz * resLoc.z;
}

inline std::string LiteToLower(std::string s)
{
    for (char& ch : s)
        ch = static_cast<char>(std::tolower(static_cast<unsigned char>(ch)));
    return s;
}
} // namespace

void Actor::ResetLiteDamage()
{
    m_lite.dmgFront = 0.0f;
    m_lite.dmgRear = 0.0f;
    m_lite.dmgLeft = 0.0f;
    m_lite.dmgRight = 0.0f;
    m_lite.dmgRoof = 0.0f;
    m_lite.dmgEngine = 0.0f;
    m_lite.hitCooldown = 0.0f;
    m_lite.pendingDents.clear();
    for (auto& pt : m_lite.parts)
    {
        pt.openAngle = 0.0f;
        pt.openAngVel = 0.0f;
        pt.sagAngle = 0.0f;
        pt.detached = false;
        pt.worldVel = Vector3::ZERO;
        pt.worldAngVel = Vector3::ZERO;
    }
    for (auto& cd : m_lite.cmdDoors)
    {
        cd.isOpen = false;
        cd.openAngle = 0.0f;
        cd.openAngVel = 0.0f;
        cd.needsCloseReskin = true;
    }
}

void Actor::BuildLitePhysics()
{
    m_lite.built = true;
    m_lite.active = false;
    m_lite.dirty = true;
    m_lite.partsBuilt = false;
    m_lite.wheels.clear();
    m_lite.hullPointsLocal.clear();
    m_lite.nodeLocalRest.clear();
    m_lite.nodeIsWheel.clear();

    if (ar_num_nodes < 4 || !ar_nodes || ar_initial_node_positions.size() < static_cast<size_t>(ar_num_nodes))
        return;

    // 1. Canonical rest axes from undeformed spawn pose (matches GetDirection() / GetUp())
    Vector3 fwd(-1.0f, 0.0f, 0.0f);
    if (ar_main_camera_node_pos >= 0 && ar_main_camera_node_pos < ar_num_nodes &&
        ar_main_camera_node_dir >= 0 && ar_main_camera_node_dir < ar_num_nodes)
    {
        Vector3 d = ar_main_camera_dir_corr *
            (ar_initial_node_positions[ar_main_camera_node_pos] - ar_initial_node_positions[ar_main_camera_node_dir]);
        d.y = 0.0f;
        if (d.squaredLength() > 1e-4f)
            fwd = d.normalisedCopy();
    }
    Vector3 up = Vector3::UNIT_Y;
    Vector3 right = fwd.crossProduct(up);
    if (right.squaredLength() < 1e-4f) right = Vector3::UNIT_Z;
    else right.normalise();
    up = right.crossProduct(fwd).normalisedCopy();

    m_lite.initFwd = fwd;
    m_lite.initUp = up;
    m_lite.initRight = right;

    // 2. Total mass & center of mass in undeformed spawn space
    double totalM = 0.0;
    double cx = 0.0, cy = 0.0, cz = 0.0;
    for (int i = 0; i < ar_num_nodes; ++i)
    {
        const double m = std::max(0.5, static_cast<double>(ar_nodes[i].mass));
        const Vector3& p = ar_initial_node_positions[i];
        totalM += m;
        cx += m * p.x;
        cy += m * p.y;
        cz += m * p.z;
    }
    m_lite.mass = static_cast<float>(std::clamp(totalM, 250.0, 90000.0));
    m_lite.invMass = 1.0f / m_lite.mass;
    m_lite.initCm = (totalM > 1.0)
        ? Vector3(static_cast<float>(cx / totalM), static_cast<float>(cy / totalM), static_cast<float>(cz / totalM))
        : Vector3::ZERO;

    // 3. Mark wheel nodes & cache every node's rest position in chassis local (X=fwd, Y=up, Z=right)
    m_lite.nodeIsWheel.assign(ar_num_nodes, 0);
    for (int wi = 0; wi < ar_num_wheels; ++wi)
    {
        const auto& wh = ar_wheels[wi];
        if (wh.wh_axis_node_0) m_lite.nodeIsWheel[wh.wh_axis_node_0->pos] = 1;
        if (wh.wh_axis_node_1) m_lite.nodeIsWheel[wh.wh_axis_node_1->pos] = 1;
        for (int j = 0; j < wh.wh_num_nodes; ++j)
            if (wh.wh_nodes[j]) m_lite.nodeIsWheel[wh.wh_nodes[j]->pos] = 1;
        for (int j = 0; j < wh.wh_num_rim_nodes; ++j)
            if (wh.wh_rim_nodes[j]) m_lite.nodeIsWheel[wh.wh_rim_nodes[j]->pos] = 1;
    }

    m_lite.nodeLocalRest.resize(ar_num_nodes);
    Vector3 bmin(1e9f, 1e9f, 1e9f), bmax(-1e9f, -1e9f, -1e9f);
    for (int i = 0; i < ar_num_nodes; ++i)
    {
        const Vector3 rel = ar_initial_node_positions[i] - m_lite.initCm;
        const Vector3 loc(rel.dotProduct(fwd), rel.dotProduct(up), rel.dotProduct(right));
        m_lite.nodeLocalRest[i] = loc;
        if (!m_lite.nodeIsWheel[i] && !ar_nodes[i].nd_tyre_node && !ar_nodes[i].nd_cinecam_node)
        {
            if (loc.x < bmin.x) bmin.x = loc.x;
            if (loc.x > bmax.x) bmax.x = loc.x;
            if (loc.y < bmin.y) bmin.y = loc.y;
            if (loc.y > bmax.y) bmax.y = loc.y;
            if (loc.z < bmin.z) bmin.z = loc.z;
            if (loc.z > bmax.z) bmax.z = loc.z;
        }
    }
    if (bmin.x > bmax.x)
    {
        bmin = Vector3(-1.8f, -0.4f, -0.8f);
        bmax = Vector3(1.8f, 0.8f, 0.8f);
    }
    m_lite.chassisMin = bmin;
    m_lite.chassisMax = bmax;

    // 4. Clean box-based diagonal inertia tensor in (fwd, up, right) space (stable & crisp roll/pitch/yaw)
    const float len = std::max(1.2f, bmax.x - bmin.x);
    const float hgt = std::max(0.7f, bmax.y - bmin.y);
    const float wid = std::max(0.9f, bmax.z - bmin.z);
    // Roll (around X=fwd), Yaw (around Y=up), Pitch (around Z=right)
    const float Iroll  = std::max(120.0f, m_lite.mass * (hgt * hgt + wid * wid) / 10.0f);
    const float Iyaw   = std::max(220.0f, m_lite.mass * (len * len + wid * wid) / 10.5f);
    const float Ipitch = std::max(220.0f, m_lite.mass * (len * len + hgt * hgt) / 10.5f);
    m_lite.inertiaLocal = Vector3(Iroll, Iyaw, Ipitch);
    m_lite.invInertiaLocal = Vector3(1.0f / Iroll, 1.0f / Iyaw, 1.0f / Ipitch);

    // 5. Build 14 chassis perimeter collision hull points (kept safely above wheel resting bottom so flat ground never snags)
    float lowestWheelHubY = bmin.y;
    for (int wi = 0; wi < ar_num_wheels; ++wi)
    {
        const auto& wh = ar_wheels[wi];
        if (!wh.wh_axis_node_0 || !wh.wh_axis_node_1) continue;
        const Vector3 hub = 0.5f * (m_lite.nodeLocalRest[wh.wh_axis_node_0->pos] + m_lite.nodeLocalRest[wh.wh_axis_node_1->pos]);
        if (hub.y < lowestWheelHubY) lowestWheelHubY = hub.y;
    }
    const float hullBotY = std::max(bmin.y + 0.22f, lowestWheelHubY + 0.16f);
    const float hullMidY = 0.5f * (hullBotY + bmax.y);
    const float hullTopY = bmax.y - 0.04f;
    const float xFront = bmax.x - 0.06f;
    const float xRear  = bmin.x + 0.06f;
    const float xMid   = 0.5f * (xFront + xRear);
    const float zR     = bmax.z - 0.06f;
    const float zL     = bmin.z + 0.06f;
    const float zMid   = 0.5f * (zL + zR);
    const float roofShrinkX = len * 0.18f;
    const float roofShrinkZ = wid * 0.14f;

    const float zQ1 = zL + 0.25f * (zR - zL);
    const float zQ3 = zL + 0.75f * (zR - zL);
    const float xQ1 = xRear + 0.25f * (xFront - xRear);
    const float xQ3 = xRear + 0.75f * (xFront - xRear);

    // 32 dense overlapping perimeter collision probes (prevents thin lampposts/bollards from ever snagging between bumper points!)
    m_lite.hullPointsLocal = {
        // Front bumper bar: 5 lower + 3 mid (spacing ~0.35m < 2*0.21m sphere probe!)
        Vector3(xFront, hullBotY, zL), Vector3(xFront, hullBotY, zQ1), Vector3(xFront, hullBotY, zMid),
        Vector3(xFront, hullBotY, zQ3), Vector3(xFront, hullBotY, zR),
        Vector3(xFront, hullMidY, zL), Vector3(xFront, hullMidY, zMid), Vector3(xFront, hullMidY, zR),
        // Rear bumper bar: 5 lower + 3 mid
        Vector3(xRear, hullBotY, zL), Vector3(xRear, hullBotY, zQ1), Vector3(xRear, hullBotY, zMid),
        Vector3(xRear, hullBotY, zQ3), Vector3(xRear, hullBotY, zR),
        Vector3(xRear, hullMidY, zL), Vector3(xRear, hullMidY, zMid), Vector3(xRear, hullMidY, zR),
        // Left & right body sills: 3 lower + 3 mid per side (prevents side-swipe pole trapping)
        Vector3(xQ1, hullBotY, zL), Vector3(xMid, hullBotY, zL), Vector3(xQ3, hullBotY, zL),
        Vector3(xQ1, hullBotY, zR), Vector3(xMid, hullBotY, zR), Vector3(xQ3, hullBotY, zR),
        Vector3(xQ1, hullMidY, zL), Vector3(xMid, hullMidY, zL), Vector3(xQ3, hullMidY, zL),
        Vector3(xQ1, hullMidY, zR), Vector3(xMid, hullMidY, zR), Vector3(xQ3, hullMidY, zR),
        // 4 roof corners (for rollovers & overhead obstacles)
        Vector3(xFront - roofShrinkX, hullTopY, zL + roofShrinkZ),
        Vector3(xFront - roofShrinkX, hullTopY, zR - roofShrinkZ),
        Vector3(xRear  + roofShrinkX, hullTopY, zL + roofShrinkZ),
        Vector3(xRear  + roofShrinkX, hullTopY, zR - roofShrinkZ),
    };

    // 6. Detect steered hubs from ar_hydros connectivity
    std::vector<uint8_t> nodeSteered(ar_num_nodes, 0);
    for (const auto& hb : ar_hydros)
    {
        if ((hb.hb_flags & (HYDRO_FLAG_DIR | HYDRO_FLAG_SPEED)) && static_cast<int>(hb.hb_beam_index) < ar_num_beams)
        {
            const auto& b = ar_beams[hb.hb_beam_index];
            if (b.p1) nodeSteered[b.p1->pos] = 1;
            if (b.p2) nodeSteered[b.p2->pos] = 1;
        }
    }

    float minWhX = 1e9f, maxWhX = -1e9f;
    for (int wi = 0; wi < ar_num_wheels; ++wi)
    {
        const auto& wh = ar_wheels[wi];
        if (!wh.wh_axis_node_0 || !wh.wh_axis_node_1) continue;
        const int n0 = wh.wh_axis_node_0->pos;
        const int n1 = wh.wh_axis_node_1->pos;
        const Vector3 p0 = m_lite.nodeLocalRest[n0];
        const Vector3 p1 = m_lite.nodeLocalRest[n1];
        const Vector3 hub = 0.5f * (p0 + p1);
        if (hub.x < minWhX) minWhX = hub.x;
        if (hub.x > maxWhX) maxWhX = hub.x;

        LiteWheelState lw;
        lw.wheelIdx = wi;
        lw.axisNode0 = n0;
        lw.axisNode1 = n1;
        lw.baseNodeIdx = wh.wh_base_node_idx;
        lw.numRays = wh.wh_num_nodes / 2;
        lw.restHubLocal = hub;
        Vector3 ax = p0 - p1;
        lw.halfWidth = std::max(0.08f, 0.5f * ax.length());
        lw.restAxisLocal = (ax.squaredLength() > 1e-6f) ? ax.normalisedCopy() : Vector3::UNIT_Z;
        lw.radius = (wh.wh_radius > 0.08f) ? wh.wh_radius : 0.34f;
        lw.isLeft = (hub.z < 0.0f);
        lw.isDriven = (wh.wh_propulsed != WheelPropulsion::NONE);

        bool steered = (nodeSteered[n0] != 0 || nodeSteered[n1] != 0 ||
                        (wh.wh_arm_node && nodeSteered[wh.wh_arm_node->pos] != 0));
        if (!steered)
        {
            // Check 1-hop non-tyre neighbors of hub for hydro steering links
            for (int bid : ar_node_to_beam_connections[n0])
            {
                const auto& b = ar_beams[bid];
                const int other = (b.p1->pos == n0) ? b.p2->pos : b.p1->pos;
                if (nodeSteered[other]) { steered = true; break; }
            }
        }
        lw.isSteered = steered;
        m_lite.wheels.push_back(lw);
    }

    const float midWhX = 0.5f * (minWhX + maxWhX);
    bool anySteered = false;
    bool anyDriven = false;
    for (auto& lw : m_lite.wheels)
    {
        lw.isFront = (lw.restHubLocal.x >= midWhX);
        if (lw.isSteered) anySteered = true;
        if (lw.isDriven) anyDriven = true;
    }
    if (!anySteered)
    {
        for (auto& lw : m_lite.wheels)
            if (lw.isFront) lw.isSteered = true;
    }
    if (!anyDriven && HasEngine())
    {
        for (auto& lw : m_lite.wheels)
            if (!lw.isFront) lw.isDriven = true;
    }

    // 6b. Level unloaded drooped wheel hubs to the vehicle's true flat-ground ride plane!
    // (In RoR .truck files like accord.truck, unloaded rear shocks sit at ~7cm droop below front hubs
    //  so without leveling them to the ride plane, LITE would hold the rear +7cm too high!)
    const int nW = static_cast<int>(m_lite.wheels.size());
    if (nW >= 2)
    {
        float minBotY = 1e9f, maxBotY = -1e9f;
        for (int i = 0; i < nW; ++i)
        {
            const float botY = m_lite.wheels[i].restHubLocal.y - m_lite.wheels[i].radius;
            if (botY < minBotY) minBotY = botY;
            if (botY > maxBotY) maxBotY = botY;
        }
        // Standard road vehicles (within 18cm axle-to-axle droop delta): align static ride bottoms to the level plane
        if (maxBotY - minBotY > 0.008f && maxBotY - minBotY < 0.18f)
        {
            for (int i = 0; i < nW; ++i)
                m_lite.wheels[i].restHubLocal.y = maxBotY + m_lite.wheels[i].radius;
        }
    }

    // 6c. Pair opposite wheels on each axle (for anti-roll bar) & solve EXACT 3-DOF static load equilibrium!
    // Satisfies sum(s_i)=1, sum(s_i * x_i)=0 (zero static pitch), sum(s_i * z_i)=0 (zero static roll)!
    std::vector<float> wheelLoadWeight(nW, (nW > 0) ? (1.0f / static_cast<float>(nW)) : 1.0f);
    if (nW >= 2)
    {
        float meanX = 0.0f, meanZ = 0.0f;
        for (int i = 0; i < nW; ++i)
        {
            meanX += m_lite.wheels[i].restHubLocal.x;
            meanZ += m_lite.wheels[i].restHubLocal.z;
        }
        meanX /= static_cast<float>(nW);
        meanZ /= static_cast<float>(nW);
        float sxx = 0.0f, szz = 0.0f;
        for (int i = 0; i < nW; ++i)
        {
            const float dx = m_lite.wheels[i].restHubLocal.x - meanX;
            const float dz = m_lite.wheels[i].restHubLocal.z - meanZ;
            sxx += dx * dx;
            szz += dz * dz;
        }
        float wSum = 0.0f;
        for (int i = 0; i < nW; ++i)
        {
            float s = 1.0f / static_cast<float>(nW);
            if (sxx > 1e-3f) s -= (meanX / sxx) * (m_lite.wheels[i].restHubLocal.x - meanX);
            if (szz > 1e-3f) s -= (meanZ / szz) * (m_lite.wheels[i].restHubLocal.z - meanZ);
            wheelLoadWeight[i] = Math::Clamp(s, 0.06f, 0.48f);
            wSum += wheelLoadWeight[i];
        }
        if (wSum > 1e-4f)
        {
            for (int i = 0; i < nW; ++i)
                wheelLoadWeight[i] /= wSum;
        }
    }

    for (int i = 0; i < nW; ++i)
    {
        float bestDx = 0.55f;
        for (int j = 0; j < nW; ++j)
        {
            if (i == j || m_lite.wheels[i].isLeft == m_lite.wheels[j].isLeft) continue;
            float dx = std::fabs(m_lite.wheels[i].restHubLocal.x - m_lite.wheels[j].restHubLocal.x);
            if (dx < bestDx)
            {
                bestDx = dx;
                m_lite.wheels[i].pairedWheelIdx = j;
            }
        }
    }

    // Authentic independent suspension setup matching FULL mode:
    // - Plush static sag (10.5cm road car / 11.5cm heavy truck), full 26.5cm travel for curbs & jumps
    // - Asymmetric bump (0.44) & rebound (0.78) damping just like RoR shocks2 -> smooth bump absorption, zero pogo bounce!
    const float compEq = (m_lite.mass > 4500.0f) ? 0.115f : 0.105f;
    for (int i = 0; i < nW; ++i)
    {
        auto& lw = m_lite.wheels[i];
        const float shareMass = m_lite.mass * wheelLoadWeight[i];
        lw.compEq = compEq;
        lw.suspRestLen = 0.28f;
        lw.suspTravel = compEq + 0.16f;
        lw.suspK = (shareMass * 9.81f) / compEq;
        const float critC = 2.0f * std::sqrt(lw.suspK * shareMass);
        lw.suspC = critC * 0.44f;        // plush bump compression
        lw.suspCRebound = critC * 0.78f; // controlled rebound
        lw.compression = compEq;
        lw.prevCompression = compEq;
    }
}

void Actor::BuildLitePartTable()
{
    m_lite.partsBuilt = true;
    m_lite.parts.assign(ar_flexbodies.size(), LitePartState{});
    if (ar_flexbodies.empty())
        return;

    // Works identically for FULL 2000Hz, LITE 120Hz, AND NETWORKED_OK remote peers!
    Vector3 chassisPos = m_lite.active ? m_lite.pos : GetOrbitCenter();
    Vector3 curFwd, curUp, curRight;
    if (m_lite.active)
    {
        const Matrix3 Rcur = LiteQuatToMat(m_lite.rot);
        curFwd = Rcur.GetColumn(0);
        curUp = Rcur.GetColumn(1);
        curRight = Rcur.GetColumn(2);
    }
    else
    {
        curFwd = GetDirection();
        if (curFwd.squaredLength() < 1e-4f) curFwd = Vector3(-1.0f, 0.0f, 0.0f);
        else curFwd.normalise();
        curUp = GetUp();
        if (curUp.squaredLength() < 1e-4f) curUp = Vector3::UNIT_Y;
        else curUp.normalise();
        curRight = curFwd.crossProduct(curUp);
        if (curRight.squaredLength() < 1e-4f) curRight = Vector3::UNIT_Z;
        else curRight.normalise();
        curUp = curRight.crossProduct(curFwd).normalisedCopy();
    }

    // Track unified group bounds so sibling meshes (e.g. tailgate + tailgateglass, trunk + trunklens)
    // share the EXACT same hinge pivot and swing open/closed together as one solid assembly!
    bool hasGrp[7] = {};
    Vector3 grpMin[7], grpMax[7];
    for (int g = 0; g < 7; ++g)
    {
        grpMin[g] = Vector3(1e9f, 1e9f, 1e9f);
        grpMax[g] = Vector3(-1e9f, -1e9f, -1e9f);
    }

    for (size_t i = 0; i < ar_flexbodies.size(); ++i)
    {
        auto& fb = ar_flexbodies[i];
        fb.ComputeAdaptive(*this, 0.0f);

        auto& ps = m_lite.parts[i];
        Vector3 pmin, pmax;
        if (!fb.GetRestBoundsInBasis(chassisPos, curFwd, curUp, curRight, pmin, pmax))
            continue;

        ps.centerLocal = 0.5f * (pmin + pmax);
        ps.halfHeight = Math::Clamp(0.5f * (pmax.y - pmin.y), 0.10f, 0.42f);
        ps.halfRadius = Math::Clamp(0.5f * std::max(pmax.x - pmin.x, pmax.z - pmin.z), 0.22f, 0.72f);
        const std::string low = LiteToLower(fb.GetMeshName());

        // Count non-tyre vehicle nodes once to reject full-chassis meshes (e.g. intercarpet_trunk using chassis forset)
        int totalNonTyre = 0;
        for (int ni = 0; ni < ar_num_nodes; ++ni)
            if (!ar_nodes[ni].nd_tyre_node && !ar_nodes[ni].nd_rim_node && !ar_nodes[ni].nd_cinecam_node) totalNonTyre++;
        const bool isChassisSized = (totalNonTyre > 20 && static_cast<int>(fb.GetUsedNodes().size()) > (totalNonTyre * 45) / 100);
        const bool isInteriorFloor = (low.find("carpet") != std::string::npos || low.find("intercarpet") != std::string::npos || low.find("floor") != std::string::npos);

        if (!isChassisSized && !isInteriorFloor)
        {
            if (low.find("hood") != std::string::npos || low.find("bonnet") != std::string::npos)
            {
                ps.kind = LitePartState::PART_HOOD;
            }
            else if (low.find("trunk") != std::string::npos || low.find("tailgate") != std::string::npos ||
                     low.find("boot") != std::string::npos || low.find("hatch") != std::string::npos)
            {
                ps.kind = LitePartState::PART_TRUNK;
            }
            else if (low.find("fbump") != std::string::npos || low.find("frontbump") != std::string::npos ||
                     low.find("f_bump") != std::string::npos || low.find("bumperf") != std::string::npos ||
                     (low.find("bump") != std::string::npos && ps.centerLocal.x > 0.35f))
            {
                ps.kind = LitePartState::PART_FRONT_BUMPER;
            }
            else if (low.find("rbump") != std::string::npos || low.find("rearbump") != std::string::npos ||
                     low.find("r_bump") != std::string::npos || low.find("bumperr") != std::string::npos ||
                     (low.find("bump") != std::string::npos && ps.centerLocal.x < -0.35f))
            {
                ps.kind = LitePartState::PART_REAR_BUMPER;
            }
            else if (low.find("door") != std::string::npos)
            {
                // Only swing single-sided door meshes; combined L+R door meshes use commands2 so they never clip!
                if (!(pmin.z < -0.35f && pmax.z > 0.35f))
                    ps.kind = (ps.centerLocal.z < 0.0f) ? LitePartState::PART_DOOR_LEFT : LitePartState::PART_DOOR_RIGHT;
            }
        }

        const int k = static_cast<int>(ps.kind);
        if (k > 0 && k < 7)
        {
            hasGrp[k] = true;
            grpMin[k].x = std::min(grpMin[k].x, pmin.x); grpMax[k].x = std::max(grpMax[k].x, pmax.x);
            grpMin[k].y = std::min(grpMin[k].y, pmin.y); grpMax[k].y = std::max(grpMax[k].y, pmax.y);
            grpMin[k].z = std::min(grpMin[k].z, pmin.z); grpMax[k].z = std::max(grpMax[k].z, pmax.z);
        }
    }

    // Topology forset propagation pass: ANY companion sub-mesh sharing >= 60% of its used nodes with a hinged panel
    // (trunk-mounted taillights, reverse lenses, spoilers, badges, license plates, door glass, mirrors, hood vents)
    // automatically joins that panel so opening the trunk/door NEVER leaves lights or trim floating behind!
    {
        std::vector<std::vector<NodeNum_t>> grpNodes(7);
        int totalNonTyre = 0;
        for (int ni = 0; ni < ar_num_nodes; ++ni)
            if (!ar_nodes[ni].nd_tyre_node && !ar_nodes[ni].nd_rim_node && !ar_nodes[ni].nd_cinecam_node) totalNonTyre++;

        for (size_t i = 0; i < ar_flexbodies.size(); ++i)
        {
            const int k = static_cast<int>(m_lite.parts[i].kind);
            if (k <= 0 || k >= 7) continue;
            const auto& u = ar_flexbodies[i].GetUsedNodes();
            grpNodes[k].insert(grpNodes[k].end(), u.begin(), u.end());
        }
        for (int k = 1; k < 7; ++k)
        {
            std::sort(grpNodes[k].begin(), grpNodes[k].end());
            grpNodes[k].erase(std::unique(grpNodes[k].begin(), grpNodes[k].end()), grpNodes[k].end());
        }
        for (size_t i = 0; i < ar_flexbodies.size(); ++i)
        {
            if (m_lite.parts[i].kind != LitePartState::PART_BODY) continue;
            const auto& u = ar_flexbodies[i].GetUsedNodes();
            if (u.empty()) continue;
            if (totalNonTyre > 20 && static_cast<int>(u.size()) > (totalNonTyre * 40) / 100) continue;
            int bestK = 0;
            float bestFrac = 0.0f;
            for (int k = 1; k < 7; ++k)
            {
                if (grpNodes[k].empty()) continue;
                int overlap = 0;
                for (NodeNum_t nid : u)
                {
                    if (std::binary_search(grpNodes[k].begin(), grpNodes[k].end(), nid))
                        overlap++;
                }
                const float frac = static_cast<float>(overlap) / static_cast<float>(u.size());
                if (frac >= 0.60f && frac > bestFrac)
                {
                    bestFrac = frac;
                    bestK = k;
                }
            }
            if (bestK > 0)
            {
                m_lite.parts[i].kind = static_cast<LitePartState::Kind>(bestK);
                hasGrp[bestK] = true;
                const Vector3& cl = m_lite.parts[i].centerLocal;
                grpMin[bestK].x = std::min(grpMin[bestK].x, cl.x); grpMax[bestK].x = std::max(grpMax[bestK].x, cl.x);
                grpMin[bestK].y = std::min(grpMin[bestK].y, cl.y); grpMax[bestK].y = std::max(grpMax[bestK].y, cl.y);
                grpMin[bestK].z = std::min(grpMin[bestK].z, cl.z); grpMax[bestK].z = std::max(grpMax[bestK].z, cl.z);
            }
        }
    }

    for (auto& ps : m_lite.parts)
    {
        const int k = static_cast<int>(ps.kind);
        if (k <= 0 || k >= 7 || !hasGrp[k]) continue;
        const Vector3& mn = grpMin[k];
        const Vector3& mx = grpMax[k];
        const Vector3 mid = 0.5f * (mn + mx);
        if (ps.kind == LitePartState::PART_HOOD)
        {
            ps.hingeLocal  = Vector3(mn.x + 0.04f, mx.y, mid.z);
            ps.handleLocal = Vector3(mx.x - 0.04f, mid.y + 0.08f, mid.z);
        }
        else if (ps.kind == LitePartState::PART_TRUNK)
        {
            ps.hingeLocal  = Vector3(mx.x - 0.04f, mx.y, mid.z);
            ps.handleLocal = Vector3(mn.x + 0.04f, mid.y + 0.06f, mid.z);
        }
        else if (ps.kind == LitePartState::PART_FRONT_BUMPER)
        {
            ps.hingeLocal  = Vector3(mn.x, mx.y, mid.z);
            ps.handleLocal = Vector3(mx.x, mid.y, mid.z);
        }
        else if (ps.kind == LitePartState::PART_REAR_BUMPER)
        {
            ps.hingeLocal  = Vector3(mx.x, mx.y, mid.z);
            ps.handleLocal = Vector3(mn.x, mid.y, mid.z);
        }
        else if (ps.kind == LitePartState::PART_DOOR_LEFT)
        {
            ps.hingeLocal  = Vector3(mx.x - 0.05f, mid.y, mn.z);
            ps.handleLocal = Vector3(mn.x + 0.14f, mid.y + 0.06f, mn.z - 0.04f);
        }
        else if (ps.kind == LitePartState::PART_DOOR_RIGHT)
        {
            ps.hingeLocal  = Vector3(mx.x - 0.05f, mid.y, mx.z);
            ps.handleLocal = Vector3(mn.x + 0.14f, mid.y + 0.06f, mx.z + 0.04f);
        }
    }

    // Build LITE-mode interactive commands2 doors/hatches (e.g. Accord Left_Door / Right_Door)
    // so tapping the 3D walk handles smoothly swings commands2 doors open & closed in LITE mode too!
    m_lite.cmdDoors.clear();
    if (m_lite.built && static_cast<int>(m_lite.nodeLocalRest.size()) >= ar_num_nodes)
    {
        for (size_t ci = 0; ci < ar_command_pairs.size(); ++ci)
        {
            const auto& cp = ar_command_pairs[ci];
            if (cp.isRotator || cp.beamRefs.empty()) continue;
            const std::string lowDesc = LiteToLower(cp.description);
            const bool isDoor = (lowDesc.find("door") != std::string::npos);
            const bool isHoodOrTrunk =
                lowDesc.find("hood") != std::string::npos || lowDesc.find("trunk") != std::string::npos ||
                lowDesc.find("boot") != std::string::npos || lowDesc.find("tail") != std::string::npos ||
                lowDesc.find("hatch") != std::string::npos || lowDesc.find("cab") != std::string::npos ||
                lowDesc.find("ramp") != std::string::npos;
            if (!isDoor && !isHoodOrTrunk) continue;

            // Collect endpoint candidates from the command beams
            std::vector<int> candA, candB;
            for (const auto& br : cp.beamRefs)
            {
                if (br.beamIdx < 0 || br.beamIdx >= ar_num_beams) continue;
                const auto& b = ar_beams[br.beamIdx];
                if (b.p1 && b.p2)
                {
                    candA.push_back(b.p1->pos);
                    candB.push_back(b.p2->pos);
                }
            }
            if (candA.empty()) continue;

            // Identify which endpoint is the moving panel seed (referenced by a door/panel FlexBody, or more exterior)
            auto nodeInPanelFlex = [&](int nid, std::vector<int>& outFbs) -> bool {
                outFbs.clear();
                for (size_t fi = 0; fi < ar_flexbodies.size(); ++fi)
                {
                    const auto& fb = ar_flexbodies[fi];
                    const std::string fl = LiteToLower(fb.GetMeshName());
                    const bool fbLooksPanel =
                        fl.find("door") != std::string::npos || fl.find("hood") != std::string::npos ||
                        fl.find("trunk") != std::string::npos || fl.find("hatch") != std::string::npos ||
                        fl.find("tail") != std::string::npos || fl.find("mirror") != std::string::npos ||
                        fl.find("cab") != std::string::npos || fl.find("ramp") != std::string::npos;
                    if (!fbLooksPanel) continue;
                    for (const auto& loc : fb.GetLocators())
                    {
                        if (static_cast<int>(loc.ref) == nid || static_cast<int>(loc.nx) == nid || static_cast<int>(loc.ny) == nid)
                        {
                            outFbs.push_back(static_cast<int>(fi));
                            break;
                        }
                    }
                }
                return !outFbs.empty();
            };

            int seedNode = -1;
            int anchorNode = -1;
            std::vector<int> matchedFbs;
            for (size_t k = 0; k < candA.size(); ++k)
            {
                std::vector<int> fbsA, fbsB;
                const bool inA = nodeInPanelFlex(candA[k], fbsA);
                const bool inB = nodeInPanelFlex(candB[k], fbsB);
                if (inB && !inA) { seedNode = candB[k]; anchorNode = candA[k]; matchedFbs = fbsB; break; }
                if (inA && !inB) { seedNode = candA[k]; anchorNode = candB[k]; matchedFbs = fbsA; break; }
                if (inA && inB)
                {
                    const float zA = std::fabs(m_lite.nodeLocalRest[candA[k]].z);
                    const float zB = std::fabs(m_lite.nodeLocalRest[candB[k]].z);
                    if (zB >= zA) { seedNode = candB[k]; anchorNode = candA[k]; matchedFbs = fbsB; }
                    else          { seedNode = candA[k]; anchorNode = candB[k]; matchedFbs = fbsA; }
                    break;
                }
            }
            if (seedNode < 0 || matchedFbs.empty()) continue;

            const float seedZ = m_lite.nodeLocalRest[seedNode].z;
            const bool splitBySide = isDoor && (std::fabs(seedZ) > 0.15f);
            std::vector<uint8_t> nodeMark(ar_num_nodes, 0);
            LiteCmdDoor cd;
            cd.cmdPairIdx = static_cast<int>(ci);
            cd.flexBodyIndices = matchedFbs;
            cd.isHoodOrTrunk = isHoodOrTrunk;

            Vector3 dmin(1e9f, 1e9f, 1e9f), dmax(-1e9f, -1e9f, -1e9f);
            for (int fi : matchedFbs)
            {
                for (const auto& loc : ar_flexbodies[fi].GetLocators())
                {
                    const int nids[3] = { static_cast<int>(loc.ref), static_cast<int>(loc.nx), static_cast<int>(loc.ny) };
                    for (int ni : nids)
                    {
                        if (ni < 0 || ni >= ar_num_nodes || ni == anchorNode || nodeMark[ni] || m_lite.nodeIsWheel[ni])
                            continue;
                        const Vector3& lp = m_lite.nodeLocalRest[ni];
                        if (splitBySide && (lp.z * seedZ < -0.05f))
                            continue;
                        nodeMark[ni] = 1;
                        cd.nodeIndices.push_back(ni);
                        dmin.x = std::min(dmin.x, lp.x); dmax.x = std::max(dmax.x, lp.x);
                        dmin.y = std::min(dmin.y, lp.y); dmax.y = std::max(dmax.y, lp.y);
                        dmin.z = std::min(dmin.z, lp.z); dmax.z = std::max(dmax.z, lp.z);
                    }
                }
            }
            if (cd.nodeIndices.empty()) continue;

            cd.centerLocal = 0.5f * (dmin + dmax);
            if (!isHoodOrTrunk)
            {
                const bool isLeftSide = (cd.centerLocal.z < 0.0f);
                const float outerZ = isLeftSide ? dmin.z : dmax.z;
                cd.hingeLocal  = Vector3(dmax.x - 0.04f, cd.centerLocal.y, outerZ);
                cd.handleLocal = Vector3(dmin.x + 0.16f, cd.centerLocal.y + 0.08f, outerZ + (isLeftSide ? -0.14f : 0.14f));
                const Vector3 lever = cd.centerLocal - cd.hingeLocal;
                const float swingZ = -lever.x; // (0,1,0) x lever has Z = -lever.x
                cd.rotSign = isLeftSide ? ((swingZ < 0.0f) ? 1.0f : -1.0f) : ((swingZ > 0.0f) ? 1.0f : -1.0f);
            }
            else
            {
                const bool isFrontPanel = (cd.centerLocal.x >= 0.0f);
                cd.hingeLocal  = Vector3(isFrontPanel ? (dmin.x + 0.04f) : (dmax.x - 0.04f), dmax.y, cd.centerLocal.z);
                cd.handleLocal = Vector3(isFrontPanel ? (dmax.x - 0.04f) : (dmin.x + 0.04f), cd.centerLocal.y + 0.10f, cd.centerLocal.z);
                const Vector3 lever = cd.centerLocal - cd.hingeLocal;
                cd.rotSign = (lever.x >= 0.0f) ? 1.0f : -1.0f;
            }
            m_lite.cmdDoors.push_back(std::move(cd));
        }
    }
}

void Actor::CaptureLitePhysics()
{
    m_lite.dirty = false;
    m_lite.active = false;
    if (!m_lite.built || ar_num_nodes < 4 || !ar_nodes)
        return;

    double totalM = 0.0;
    double cx = 0.0, cy = 0.0, cz = 0.0;
    double vx = 0.0, vy = 0.0, vz = 0.0;
    for (int i = 0; i < ar_num_nodes; ++i)
    {
        const double m = std::max(0.5, static_cast<double>(ar_nodes[i].mass));
        const Vector3& p = ar_nodes[i].AbsPosition;
        const Vector3& v = ar_nodes[i].Velocity;
        totalM += m;
        cx += m * p.x; cy += m * p.y; cz += m * p.z;
        vx += m * v.x; vy += m * v.y; vz += m * v.z;
    }
    if (totalM < 10.0)
        return;

    m_lite.pos = Vector3(static_cast<float>(cx / totalM), static_cast<float>(cy / totalM), static_cast<float>(cz / totalM));
    m_lite.vel = Vector3(static_cast<float>(vx / totalM), static_cast<float>(vy / totalM), static_cast<float>(vz / totalM));

    Vector3 curFwd = GetDirection();
    if (curFwd.squaredLength() < 1e-4f) curFwd = m_lite.initFwd;
    else curFwd.normalise();
    Vector3 curUp = GetUp();
    if (curUp.squaredLength() < 1e-4f) curUp = Vector3::UNIT_Y;
    else curUp.normalise();
    Vector3 curRight = curFwd.crossProduct(curUp);
    if (curRight.squaredLength() < 1e-4f) curRight = Vector3::UNIT_Z;
    else curRight.normalise();
    curUp = curRight.crossProduct(curFwd).normalisedCopy();

    m_lite.rot = Quaternion(curFwd, curUp, curRight);
    m_lite.rot.normalise();
    m_lite.angVel = Vector3::ZERO;
    m_lite.active = true;
}

void Actor::RecordLiteImpact(const Vector3& localPt, const Vector3& worldPt, const Vector3& worldNormal, float impactSpeed)
{
    if (impactSpeed < 3.4f)
        return;

    // 1. Authentic RoR crash sparks on metal/wall impact
    if (ar_spark_events.size() < 16)
    {
        Vector3 sparkVel = m_lite.vel * 0.45f + worldNormal * std::min(impactSpeed * 0.4f, 6.0f);
        float intensity = Math::Clamp((impactSpeed - 3.2f) * 0.085f, 0.18f, 1.0f);
        ar_spark_events.push_back({worldPt, sparkVel, intensity});
    }

    if (m_lite.hitCooldown > 0.0f)
        return;
    m_lite.hitCooldown = 0.09f;

    const float hit = Math::Clamp((impactSpeed - 3.6f) / 18.0f, 0.05f, 1.0f);
    const float spanF = std::max(0.5f, m_lite.chassisMax.x - m_lite.chassisMin.x);
    const float spanR = std::max(0.5f, m_lite.chassisMax.z - m_lite.chassisMin.z);
    const float spanU = std::max(0.4f, m_lite.chassisMax.y - m_lite.chassisMin.y);
    const float nf = (localPt.x - m_lite.chassisMin.x) / spanF; // 0=rear .. 1=front
    const float nr = (localPt.z - 0.5f * (m_lite.chassisMin.z + m_lite.chassisMax.z)) / (0.5f * spanR);
    const float nu = (localPt.y - m_lite.chassisMin.y) / spanU;

    const bool isFront = (nf > 0.64f);
    const bool isRear  = (nf < 0.34f);
    const bool isRoof  = (nu > 0.78f && !isFront && !isRear);

    if (isFront)
    {
        m_lite.dmgFront = std::min(1.0f, m_lite.dmgFront + hit * 0.72f);
        m_lite.dmgEngine = std::min(1.0f, m_lite.dmgEngine + hit * 0.48f);
    }
    else if (isRear)
    {
        m_lite.dmgRear = std::min(1.0f, m_lite.dmgRear + hit * 0.72f);
    }
    else if (isRoof)
    {
        m_lite.dmgRoof = std::min(1.0f, m_lite.dmgRoof + hit * 0.65f);
    }
    else if (nr < 0.0f)
    {
        m_lite.dmgLeft = std::min(1.0f, m_lite.dmgLeft + hit * 0.68f);
    }
    else
    {
        m_lite.dmgRight = std::min(1.0f, m_lite.dmgRight + hit * 0.68f);
    }

    // 2. Minimal physical part reactions (pop hood/trunk, sag or detach front/rear bumper!)
    const Matrix3 R = LiteQuatToMat(m_lite.rot);
    for (size_t pi = 0; pi < m_lite.parts.size(); ++pi)
    {
        auto& ps = m_lite.parts[pi];
        if (ps.kind == LitePartState::PART_HOOD && isFront && m_lite.dmgFront > 0.24f)
        {
            ps.openAngle = std::max(ps.openAngle, 0.08f);
            ps.openAngVel = std::min(ps.openAngVel + hit * 3.8f, 4.8f);
        }
        else if (ps.kind == LitePartState::PART_TRUNK && isRear && m_lite.dmgRear > 0.28f)
        {
            ps.openAngle = std::max(ps.openAngle, 0.08f);
            ps.openAngVel = std::min(ps.openAngVel + hit * 3.2f, 4.4f);
        }
        else if (ps.kind == LitePartState::PART_FRONT_BUMPER && isFront && !ps.detached)
        {
            ps.sagAngle = std::min(0.24f, m_lite.dmgFront * 0.34f);
            if (m_lite.dmgFront > 0.56f && pi < ar_flexbodies.size())
            {
                ps.detached = true;
                const auto& fb = ar_flexbodies[pi];
                const Matrix3& fbM = fb.GetFrameBasis();
                ps.worldRot = Quaternion(fbM.GetColumn(0), fbM.GetColumn(1), fbM.GetColumn(2));
                ps.worldRot.normalise();
                const Vector3 partCenterWorld = m_lite.pos + R * ps.centerLocal;
                const Vector3 originDiffWorld = fb.GetFrameOrigin() - partCenterWorld;
                // Store offset from geometric center -> FlexBody origin in part's local basis so collisions use TRUE bumper bounds!
                ps.frameOffsetFromCenter = Vector3(
                    fbM.GetColumn(0).dotProduct(originDiffWorld),
                    fbM.GetColumn(1).dotProduct(originDiffWorld),
                    fbM.GetColumn(2).dotProduct(originDiffWorld));
                ps.worldPos = partCenterWorld;
                Vector3 outDir = partCenterWorld - m_lite.pos;
                outDir.y = 0.0f;
                if (outDir.squaredLength() > 1e-4f) outDir.normalise();
                else outDir = R.GetColumn(0);
                ps.worldVel = m_lite.vel * 0.30f + outDir * 2.2f + worldNormal * std::min(impactSpeed * 0.22f, 2.8f) + Vector3(0.0f, 1.45f, 0.0f);
                ps.worldAngVel = Vector3(1.2f, 2.0f, -1.5f);
            }
        }
        else if (ps.kind == LitePartState::PART_REAR_BUMPER && isRear && !ps.detached)
        {
            ps.sagAngle = std::min(0.24f, m_lite.dmgRear * 0.34f);
            if (m_lite.dmgRear > 0.56f && pi < ar_flexbodies.size())
            {
                ps.detached = true;
                const auto& fb = ar_flexbodies[pi];
                const Matrix3& fbM = fb.GetFrameBasis();
                ps.worldRot = Quaternion(fbM.GetColumn(0), fbM.GetColumn(1), fbM.GetColumn(2));
                ps.worldRot.normalise();
                const Vector3 partCenterWorld = m_lite.pos + R * ps.centerLocal;
                const Vector3 originDiffWorld = fb.GetFrameOrigin() - partCenterWorld;
                ps.frameOffsetFromCenter = Vector3(
                    fbM.GetColumn(0).dotProduct(originDiffWorld),
                    fbM.GetColumn(1).dotProduct(originDiffWorld),
                    fbM.GetColumn(2).dotProduct(originDiffWorld));
                ps.worldPos = partCenterWorld;
                Vector3 outDir = partCenterWorld - m_lite.pos;
                outDir.y = 0.0f;
                if (outDir.squaredLength() > 1e-4f) outDir.normalise();
                else outDir = -R.GetColumn(0);
                ps.worldVel = m_lite.vel * 0.30f + outDir * 2.2f + worldNormal * std::min(impactSpeed * 0.22f, 2.8f) + Vector3(0.0f, 1.35f, 0.0f);
                ps.worldAngVel = Vector3(-1.1f, -1.8f, 1.4f);
            }
        }
        else if (ps.kind == LitePartState::PART_DOOR_LEFT && !isFront && !isRear && nr < -0.25f && m_lite.dmgLeft > 0.38f)
        {
            ps.openAngle = std::min(0.42f, ps.openAngle + hit * 0.25f);
        }
        else if (ps.kind == LitePartState::PART_DOOR_RIGHT && !isFront && !isRear && nr > 0.25f && m_lite.dmgRight > 0.38f)
        {
            ps.openAngle = std::min(0.42f, ps.openAngle + hit * 0.25f);
        }
    }

    // 3. Queue ONE bounded minimal body dent (applied ONCE on impact frame, zero per-frame CPU!)
    if (m_lite.pendingDents.size() < 4 && hit > 0.14f)
    {
        const Vector3 rx = R.GetColumn(0), ry = R.GetColumn(1), rz = R.GetColumn(2);
        Vector3 inwardLoc(rx.dotProduct(worldNormal), ry.dotProduct(worldNormal), rz.dotProduct(worldNormal));
        if (inwardLoc.squaredLength() < 1e-5f)
            inwardLoc = (-localPt).normalisedCopy();
        else
            inwardLoc.normalise();
        LitePendingDent dent;
        dent.hitLocal = localPt;
        dent.inwardLocal = inwardLoc;
        dent.radius = 0.68f;
        dent.maxDepth = Math::Clamp(hit * 0.055f, 0.014f, 0.065f);
        dent.intensity = Math::Clamp(hit * 0.85f, 0.18f, 0.90f);
        m_lite.pendingDents.push_back(dent);
    }
}

void Actor::StepLitePhysics(Collisions* collisions, float gravity, bool doUpdate, int num_steps, bool hasWater, float waterLine, float waterTime)
{
    const float dt = m_step_dt;
    if (m_lite.hitCooldown > 0.0f)
        m_lite.hitCooldown = std::max(0.0f, m_lite.hitCooldown - dt);

    // 1. Responsive steering state (exact same feel & speed coupling as FULL mode)
    if (ar_hydro_dir_state != 0.0f || ar_hydro_dir_command != 0.0f)
    {
        const float sens = Math::Clamp(ar_steering_sensitivity, 0.5f, 2.0f);
        if (ar_hydro_dir_command != 0.0f)
        {
            const float rate = (ar_hydro_speed_coupling_enabled
                ? std::max(1.55f, 3.6f / (1.0f + std::abs(ar_wheel_speed) * 0.042f))
                : 3.6f) * sens;
            const float step = dt * rate;
            if (ar_hydro_dir_state > ar_hydro_dir_command)
                ar_hydro_dir_state = std::max(ar_hydro_dir_command, ar_hydro_dir_state - step);
            else
                ar_hydro_dir_state = std::min(ar_hydro_dir_command, ar_hydro_dir_state + step);
        }
        else
        {
            const float dirdelta = dt * (2.8f * sens);
            if (ar_hydro_dir_state > dirdelta) ar_hydro_dir_state -= dirdelta;
            else if (ar_hydro_dir_state < -dirdelta) ar_hydro_dir_state += dirdelta;
            else ar_hydro_dir_state = 0.0f;
        }
        ar_hydro_dir_state = Math::Clamp(ar_hydro_dir_state, -1.0f, 1.0f);
    }

    // 2. Engine & transmission step (8x micro-substeps at ~960 Hz -> crisp clutch & torque at <0.001 ms!)
    if (ar_engine)
    {
        if (ar_cc_enabled)
        {
            if (!ar_engine->isRunning() || ar_brake > 0.12f || ar_parking_brake || ar_engine->getGear() < 0)
            {
                ar_cc_enabled = false;
                ar_cc_integral = 0.0f;
                ar_engine->autoSetAcc(m_user_throttle);
            }
            else if (doUpdate)
            {
                const float curSpeed = std::max(GetSpeedMs(), std::fabs(ar_wheel_speed));
                const float err = ar_cc_target_speed_ms - curSpeed;
                ar_cc_integral = Math::Clamp(ar_cc_integral + err * 0.012f, -0.22f, 0.58f);
                const float ccAcc = Math::Clamp(0.14f + err * 0.42f + ar_cc_integral, 0.0f, 1.0f);
                ar_engine->autoSetAcc(std::max(m_user_throttle, ccAcc));
            }
        }
        const float engDt = dt * 0.125f;
        for (int es = 0; es < 8; ++es)
            ar_engine->UpdateEngine(engDt, (doUpdate && es == 7) ? 1 : 0);
    }

    const Matrix3 R = LiteQuatToMat(m_lite.rot);
    const Vector3 fwd = R.GetColumn(0);
    const Vector3 up = R.GetColumn(1);
    const Vector3 right = R.GetColumn(2);

    const float fwdSpeed = m_lite.vel.dotProduct(fwd);
    const float absFwdSpeed = std::fabs(fwdSpeed);

    // Realistic speed-sensitive steering angle (36 deg low speed -> 20 deg highway, zero artificial drift assist)
    const float maxSteerRad = Math::Clamp(0.62f / (1.0f + absFwdSpeed * 0.018f), 0.34f, 0.62f);
    const float targetSteerRad = ar_hydro_dir_state * maxSteerRad;

    Vector3 fTotal(0.0f, m_lite.mass * gravity, 0.0f);
    Vector3 tauTotal = Vector3::ZERO;

    int numDriven = 0;
    for (const auto& lw : m_lite.wheels)
        if (lw.isDriven) ++numDriven;
    float engineWheelTorque = (ar_engine && ar_engine->isRunning())
        ? ar_engine->getTorque() * m_tune_power_mul * (1.0f - 0.30f * m_lite.dmgEngine)
        : 0.0f;
    if (m_has_axles_section)
        engineWheelTorque *= 2.0f;
    const float perDrivenTorque = (numDriven > 0) ? (engineWheelTorque / static_cast<float>(numDriven)) : 0.0f;
    const float totalFootBrakeForce = std::max(m_lite.mass * 10.5f, ar_brake_force * 1.4f);
    const float nWheelsF = std::max(1.0f, static_cast<float>(m_lite.wheels.size()));

    // 3. First pass: 3-point longitudinal tire footprint raycasts (smoothly climbs curbs & speed bumps!)
    for (auto& lw : m_lite.wheels)
    {
        lw.prevCompression = lw.compression;
        lw.steerAngle = lw.isSteered ? targetSteerRad : 0.0f;
        const Vector3 rayStartCenter = m_lite.pos + R * (lw.restHubLocal + Vector3(0.0f, lw.suspRestLen, 0.0f));
        const Vector3 rayDir = -up;
        const float distMax = lw.suspRestLen + lw.compEq + lw.radius + m_tune_ride_height;
        const float cs0 = std::cos(lw.steerAngle), sn0 = std::sin(lw.steerAngle);
        const Vector3 whFwd = fwd * cs0 + right * sn0;

        // Sample 3 points along tire contact patch: center, front lip (+0.34r), rear lip (-0.34r)
        // Outer lip rays are adjusted by chord height (r - sqrt(r^2 - dx^2) ≈ 0.06*r) so circular tire smoothly rolls up curbs!
        const float offsets[3] = { 0.0f, lw.radius * 0.34f, -lw.radius * 0.34f };
        const float chordLift[3] = { 0.0f, lw.radius * 0.06f, lw.radius * 0.06f };
        bool anyHit = false;
        float bestComp = -1.0f;
        Vector3 bestPos = Vector3::ZERO;
        Vector3 bestN = Vector3::UNIT_Y;
        ground_model_t* bestGm = nullptr;

        if (collisions)
        {
            for (int ri = 0; ri < 3; ++ri)
            {
                const float rMax = distMax - chordLift[ri];
                float hitDist = rMax;
                Vector3 hitN = Vector3::UNIT_Y;
                ground_model_t* hitGm = nullptr;
                const Vector3 rs = rayStartCenter + whFwd * offsets[ri];
                if (collisions->raycastDown(rs, rayDir, rMax, hitDist, hitN, hitGm))
                {
                    const float c = Math::Clamp(rMax - hitDist, 0.0f, lw.suspTravel);
                    if (!anyHit || c > bestComp)
                    {
                        anyHit = true;
                        bestComp = c;
                        bestPos = rs + rayDir * hitDist;
                        bestN = hitN;
                        bestGm = hitGm;
                    }
                }
            }
        }

        if (anyHit)
        {
            lw.grounded = true;
            lw.compression = bestComp;
            lw.contactPos = bestPos;
            lw.contactNormal = bestN;
            lw.contactGm = bestGm;
        }
        else
        {
            lw.grounded = false;
            lw.compression = std::max(0.0f, lw.compression - dt * 1.4f);
            lw.contactGm = nullptr;
        }
    }

    // 4. Second pass: independent suspension (asymmetric bump/rebound + sway bar) & Pacejka road tires
    float sumWheelSpeed = 0.0f;
    float sumDrivenOmega = 0.0f;
    int groundedDriven = 0;

    for (size_t wi = 0; wi < m_lite.wheels.size(); ++wi)
    {
        auto& lw = m_lite.wheels[wi];
        if (!lw.grounded)
        {
            // Free-spinning airborne wheel with realistic rotational inertia
            const float wheelI = std::max(0.9f, lw.radius * lw.radius * 18.0f);
            if (lw.isDriven && std::fabs(perDrivenTorque) > 1.0f)
                lw.omega += (perDrivenTorque / wheelI) * dt;
            else
                lw.omega *= std::max(0.0f, 1.0f - dt * 1.2f);
            if (ar_brake > 0.05f || (ar_parking_brake && !lw.isFront))
                lw.omega *= std::max(0.0f, 1.0f - dt * 16.0f);
            lw.omega = Math::Clamp(lw.omega, -220.0f, 220.0f);
            lw.spinAngle += lw.omega * dt;
            lw.slipMag = 0.0f;
            lw.avgSlip *= 0.94f;
            continue;
        }

        const float effK = lw.suspK * m_tune_susp_mul;
        const float dampScale = std::sqrt(m_tune_susp_mul);
        const float compVel = (lw.compression - lw.prevCompression) / dt;
        // Authentic RoR asymmetric shock damping: plush bump compression (0.44), controlled rebound (0.78)!
        const float effC = ((compVel >= 0.0f) ? lw.suspC : lw.suspCRebound) * dampScale;
        float fSusp = effK * lw.compression + effC * compVel;
        // Progressive bump-stop near full compression (prevents bottoming out on hard landings & high curbs)
        if (lw.compression > lw.suspTravel * 0.82f)
            fSusp += effK * 2.8f * (lw.compression - lw.suspTravel * 0.82f);
        // Anti-roll bar across left/right axle pair (natural body roll in corners)
        if (lw.pairedWheelIdx >= 0 && lw.pairedWheelIdx < static_cast<int>(m_lite.wheels.size()))
        {
            const float diffComp = lw.compression - m_lite.wheels[lw.pairedWheelIdx].compression;
            fSusp += diffComp * (effK * 0.36f);
        }
        fSusp = Math::Clamp(fSusp, 0.0f, m_lite.mass * 24.0f / nWheelsF);

        // Apply suspension force along surface normal at contact point
        const Vector3 rContact = lw.contactPos - m_lite.pos;
        const Vector3 fNormalVec = lw.contactNormal * fSusp;
        fTotal += fNormalVec;
        tauTotal += rContact.crossProduct(fNormalVec);

        // Wheel heading vectors projected onto contact plane
        const float cs = std::cos(lw.steerAngle);
        const float sn = std::sin(lw.steerAngle);
        Vector3 wFwd = fwd * cs + right * sn;
        wFwd -= lw.contactNormal * wFwd.dotProduct(lw.contactNormal);
        if (wFwd.squaredLength() > 1e-5f) wFwd.normalise();
        else wFwd = fwd;
        Vector3 wRight = wFwd.crossProduct(lw.contactNormal);
        if (wRight.squaredLength() > 1e-5f) wRight.normalise();
        else wRight = right;

        const Vector3 vContact = m_lite.vel + m_lite.angVel.crossProduct(rContact);
        const float vLong = vContact.dotProduct(wFwd);
        const float vLat  = vContact.dotProduct(wRight);

        // Surface friction multiplier from RoR ground model (asphalt vs desert sand/dirt/gravel!)
        float muSurf = 1.06f;
        if (lw.contactGm)
        {
            if (lw.contactGm->fx_type == Collisions::FX_DUSTY) muSurf = 0.82f;
            else if (lw.contactGm->fx_type == Collisions::FX_CLUMPY) muSurf = 0.76f;
            else muSurf = Math::Clamp(lw.contactGm->ms * 0.98f, 0.72f, 1.18f);
        }

        const bool isHandbraked = ar_parking_brake && !lw.isFront;
        const float muLong = muSurf * 1.18f * m_tune_grip_mul;
        // Normal planted road tire grip (crisp radial turn-in, planted rear; only slides on handbrake or loose dirt/sand!)
        const float muLat = muSurf * m_tune_grip_mul * (isHandbraked ? 0.58f : (lw.isFront ? 1.34f : 1.12f));

        // Longitudinal force: engine drive + braking + rolling resistance
        float fLong = 0.0f;
        if (lw.isDriven && !isHandbraked)
            fLong += perDrivenTorque / std::max(0.15f, lw.radius);

        // Foot brake / handbrake (opposes longitudinal motion cleanly, holds stationary on hills!)
        float brakeCap = 0.0f;
        if (ar_brake > 0.01f)
            brakeCap += (totalFootBrakeForce / nWheelsF) * ar_brake;
        if (isHandbraked)
            brakeCap += (m_lite.mass * 14.0f) / std::max(1.0f, nWheelsF * 0.5f);

        // Rolling resistance + gentle engine drag when off-throttle
        fLong -= vLong * (m_lite.mass * 0.055f / nWheelsF);

        if (brakeCap > 0.0f)
        {
            const float stopForce = -(vLong * (m_lite.mass / nWheelsF)) / std::max(dt * 3.0f, 0.025f);
            fLong += Math::Clamp(stopForce, -brakeCap, brakeCap);
        }

        // Authentic road Pacejka tire curve: crisp radial street-tire cornering (peaks ~11 deg slip angle, zero drift bias!)
        const float speedRef = std::max(std::fabs(vLong), 1.4f);
        const float slipAngle = std::atan2(vLat, speedRef);
        const float B = isHandbraked ? 3.8f : 8.2f;
        const float C = 1.35f;
        float fLat = -fSusp * muLat * std::sin(C * std::atan(B * slipAngle));
        // Low-speed lateral static hold so parked cars don't creep sideways on sloped dunes
        if (std::fabs(vLong) < 1.2f && std::fabs(vLat) < 1.0f)
        {
            const float holdLat = -(vLat * (m_lite.mass / nWheelsF)) / std::max(dt * 4.0f, 0.035f);
            const float latMax = fSusp * muLat;
            fLat = Math::Clamp(holdLat, -latMax, latMax);
        }

        // Combined friction ellipse: preserve steering authority under moderate throttle, allow wheelspin at full power
        const float maxLong = std::max(1.0f, fSusp * muLong);
        const float maxLat  = std::max(1.0f, fSusp * muLat);
        float nx = fLong / (maxLong * 1.15f);
        float ny = fLat / maxLat;
        const float nLen = std::sqrt(nx * nx + ny * ny);
        float wheelSpinExcess = 0.0f;
        if (nLen > 1.0f)
        {
            if (std::fabs(nx) > 1.12f)
                wheelSpinExcess = std::min((std::fabs(nx) - 1.12f) * 3.5f, 4.5f);
            const float invN = 1.0f / nLen;
            fLong *= invN;
            fLat *= invN;
        }

        // Apply tire force at realistic anti-dive/anti-squat roll center height
        const Vector3 tireArm = rContact + up * (lw.radius * 0.46f);
        const Vector3 fTire = wFwd * fLong + wRight * fLat;
        fTotal += fTire;
        tauTotal += tireArm.crossProduct(fTire);

        // Realistic wheel angular inertia & spin-up animation (smooth spin-up on launch, lockup on heavy brake, crisp rolling!)
        const float effR = std::max(0.15f, lw.radius);
        const float rollOmega = vLong / effR;
        if (isHandbraked)
        {
            lw.omega += (0.0f - lw.omega) * std::min(1.0f, dt * 32.0f);
        }
        else if (ar_brake > 0.72f && std::fabs(vLong) > 2.5f)
        {
            // Heavy braking slows wheel slightly below rolling speed (realistic tire lock/skid!)
            const float lockTarget = rollOmega * Math::Clamp(1.0f - (ar_brake - 0.65f) * 1.4f, 0.15f, 1.0f);
            lw.omega += (lockTarget - lw.omega) * std::min(1.0f, dt * 22.0f);
        }
        else
        {
            float targetOmega = rollOmega;
            if (lw.isDriven && wheelSpinExcess > 0.05f)
                targetOmega += ((perDrivenTorque >= 0.0f) ? 1.0f : -1.0f) * (wheelSpinExcess * 1.25f) / effR;
            const float spinRate = (lw.isDriven && wheelSpinExcess > 0.05f) ? 16.0f : 32.0f;
            lw.omega += (targetOmega - lw.omega) * std::min(1.0f, dt * spinRate);
        }
        lw.spinAngle = std::fmod(lw.spinAngle + lw.omega * dt, 6283.1853f);

        const float longSlip = std::fabs(lw.omega * lw.radius - vLong);
        const float latSlip = (std::fabs(vLat) > 1.1f) ? std::fabs(vLat) : 0.0f;
        lw.slipMag = std::sqrt(longSlip * longSlip + latSlip * latSlip);
        lw.avgSlip = lw.avgSlip * 0.88f + lw.slipMag * 0.12f;

        if (lw.isDriven)
        {
            sumDrivenOmega += lw.omega;
            groundedDriven++;
        }
        sumWheelSpeed += lw.omega * lw.radius;
    }

    // Feed wheel speed back to RoR Engine & gauges
    ar_wheel_speed = (m_lite.wheels.empty()) ? fwdSpeed : (sumWheelSpeed / nWheelsF);
    ar_avg_wheel_speed = ar_avg_wheel_speed * 0.92f + ar_wheel_speed * 0.08f;
    if (ar_engine)
    {
        const float avgOmega = (groundedDriven > 0)
            ? (sumDrivenOmega / static_cast<float>(groundedDriven))
            : (m_lite.wheels.empty() ? 0.0f : (ar_wheel_speed / std::max(0.15f, m_lite.wheels[0].radius)));
        ar_engine->setWheelSpin(avgOmega * RAD_PER_SEC_TO_RPM);
    }

    // 5. Aerodynamic drag + subtle yaw/roll stabilization + water buoyancy
    const float spdSq = m_lite.vel.squaredLength();
    if (spdSq > 1e-4f)
    {
        const float spd = std::sqrt(spdSq);
        const float dragCoef = (m_lite.mass > 4500.0f) ? 1.65f : 0.42f;
        fTotal -= m_lite.vel * (dragCoef * spd);
    }
    if (hasWater && m_lite.pos.y < waterLine + 0.6f)
    {
        const float waveY = waterLine + 0.05f * std::sin(m_lite.pos.x * 0.16f + waterTime * 1.4f) * std::cos(m_lite.pos.z * 0.14f + waterTime * 1.1f);
        const float subm = Math::Clamp((waveY - (m_lite.pos.y - 0.55f)) * 0.9f, 0.0f, 1.0f);
        if (subm > 0.01f)
        {
            ar_in_water = true;
            ar_underwater_nodes = static_cast<int>(subm * ar_num_nodes);
            fTotal.y += m_lite.mass * (-gravity) * 0.92f * subm;
            fTotal -= m_lite.vel * (m_lite.mass * 1.8f * subm);
            tauTotal -= m_lite.angVel * (m_lite.mass * 2.2f * subm);
        }
        else
        {
            ar_in_water = false;
            ar_underwater_nodes = 0;
        }
    }
    else
    {
        ar_in_water = false;
        ar_underwater_nodes = 0;
    }

    // 6. Integrate 6-DOF linear & angular motion (semi-implicit Euler)
    m_lite.vel += fTotal * (m_lite.invMass * dt);
    const Vector3 dAngVel = LiteApplyInvInertiaWorld(R, m_lite.invInertiaLocal, tauTotal);
    m_lite.angVel += dAngVel * dt;

    // Gentle roll/pitch damping; let tires damp yaw physically (no sluggish artificial yaw drag!)
    const float wFwd = m_lite.angVel.dotProduct(fwd);
    const float wUp  = m_lite.angVel.dotProduct(up);
    const float wRgt = m_lite.angVel.dotProduct(right);
    const float rpDamp = std::max(0.0f, 1.0f - dt * 1.35f);
    const float ywDamp = std::max(0.0f, 1.0f - dt * 0.25f);
    m_lite.angVel = fwd * (wFwd * rpDamp) + up * (wUp * ywDamp) + right * (wRgt * rpDamp);
    const float wSq = m_lite.angVel.squaredLength();
    if (wSq > 100.0f)
        m_lite.angVel *= 10.0f / std::sqrt(wSq);

    m_lite.pos += m_lite.vel * dt;
    const Quaternion wq(0.0f, m_lite.angVel.x, m_lite.angVel.y, m_lite.angVel.z);
    const Quaternion dq = wq * m_lite.rot;
    m_lite.rot.w += 0.5f * dt * dq.w;
    m_lite.rot.x += 0.5f * dt * dq.x;
    m_lite.rot.y += 0.5f * dt * dq.y;
    m_lite.rot.z += 0.5f * dt * dq.z;
    m_lite.rot.normalise();

    // 7. ZERO-BOUNCE Sequential-Impulse Chassis Hull Collisions + Anti-Pole-Snag Deflection (restitution = 0.0!)
    if (collisions)
    {
        const Matrix3 Rnew = LiteQuatToMat(m_lite.rot);
        Vector3 totalPosCorr = Vector3::ZERO;
        Vector3 maxHorizCorr = Vector3::ZERO;
        float maxHorizCorrSq = 0.0f;
        Vector3 impactNormalSum = Vector3::ZERO;
        int hitCount = 0;
        int impactCount = 0;
        for (const Vector3& lp : m_lite.hullPointsLocal)
        {
            const Vector3 rWorld = Rnew * lp;
            const Vector3 wp = m_lite.pos + rWorld;
            Vector3 normal;
            float pen = 0.0f;
            ground_model_t* gm = nullptr;
            if (!collisions->queryPointCollision(wp, 0.16f, normal, pen, gm))
                continue;

            hitCount++;
            const bool isHorizObstacle = (std::fabs(normal.y) < 0.45f);
            // Collect soft positional push-out (applied below — zero velocity injection!)
            const float pushMag = std::min(pen, isHorizObstacle ? 0.22f : 0.12f);
            const Vector3 pushVec = normal * pushMag;
            totalPosCorr += pushVec;
            if (isHorizObstacle && pushVec.squaredLength() > maxHorizCorrSq)
            {
                maxHorizCorrSq = pushVec.squaredLength();
                maxHorizCorr = pushVec;
            }

            const Vector3 vPt = m_lite.vel + m_lite.angVel.crossProduct(rWorld);
            const float vN = vPt.dotProduct(normal);
            if (vN < 0.0f)
            {
                impactCount++;
                impactNormalSum += normal;
                const float impactSpeed = -vN;
                const Vector3 rxn = rWorld.crossProduct(normal);
                const Vector3 invIrxn = LiteApplyInvInertiaWorld(Rnew, m_lite.invInertiaLocal, rxn);
                const float denom = m_lite.invMass + normal.dotProduct(invIrxn.crossProduct(rWorld));
                // Strictly inelastic e = 0.0 -> dead plastic crunch, ZERO rubber-ball bounce!
                const float jn = -vN / std::max(1e-6f, denom);
                const Vector3 impN = normal * jn;
                m_lite.vel += impN * m_lite.invMass;
                m_lite.angVel += invIrxn * jn;

                // Tangential wall-scrape Coulomb friction (lower on thin vertical poles so car glides off instead of snagging!)
                const float wallMu = isHorizObstacle ? 0.28f : 0.48f;
                const Vector3 vPtAfter = m_lite.vel + m_lite.angVel.crossProduct(rWorld);
                Vector3 vTan = vPtAfter - normal * vPtAfter.dotProduct(normal);
                const float vTanLen = vTan.length();
                if (vTanLen > 0.05f)
                {
                    const Vector3 tDir = vTan / vTanLen;
                    const Vector3 rxt = rWorld.crossProduct(tDir);
                    const Vector3 invIrxt = LiteApplyInvInertiaWorld(Rnew, m_lite.invInertiaLocal, rxt);
                    const float denomT = m_lite.invMass + tDir.dotProduct(invIrxt.crossProduct(rWorld));
                    const float jt = Math::Clamp(-vTanLen / std::max(1e-6f, denomT), -jn * wallMu, jn * wallMu);
                    const Vector3 impT = tDir * jt;
                    m_lite.vel += impT * m_lite.invMass;
                    m_lite.angVel += invIrxt * jt;
                }

                // Trigger sparks + minimal damage (hood pop, bumper detach, subtle bounded dent)
                RecordLiteImpact(lp, wp, normal, impactSpeed);
            }
            else if (vPt.squaredLength() > 28.0f && ar_spark_events.size() < 16)
            {
                // High-speed scraping sparks
                ar_spark_events.push_back({wp, vPt * 0.5f, 0.32f});
            }
        }
        if (impactCount > 1 && impactNormalSum.squaredLength() > 1e-4f)
        {
            // Prevent multi-probe sequential-impulse over-bounce when 5+ bumper probes hit a flat wall simultaneously!
            const Vector3 avgN = impactNormalSum.normalisedCopy();
            const float vOut = m_lite.vel.dotProduct(avgN);
            if (vOut > 0.85f)
                m_lite.vel -= avgN * (vOut - 0.85f);
        }
        if (hitCount > 0)
        {
            const float invCnt = 1.0f / static_cast<float>(hitCount);
            Vector3 avgCorr = totalPosCorr * (invCnt * 0.72f);
            // Guarantee clean separation from thin vertical poles/bollards even when multiple points touch simultaneously!
            if (maxHorizCorrSq > avgCorr.squaredLength())
                avgCorr = Vector3(maxHorizCorr.x * 0.85f, avgCorr.y, maxHorizCorr.z * 0.85f);
            m_lite.pos += avgCorr;
        }
    }

    // 8. Detached-part rigid-body collision (uses TRUE geometric center, collides against road AND car AABB -> never falls under car!)
    for (auto& ps : m_lite.parts)
    {
        if (!ps.detached)
            continue;
        ps.worldVel.y += gravity * dt;
        ps.worldPos += ps.worldVel * dt;
        const Quaternion pwq(0.0f, ps.worldAngVel.x, ps.worldAngVel.y, ps.worldAngVel.z);
        const Quaternion pdq = pwq * ps.worldRot;
        ps.worldRot.w += 0.5f * dt * pdq.w;
        ps.worldRot.x += 0.5f * dt * pdq.x;
        ps.worldRot.y += 0.5f * dt * pdq.y;
        ps.worldRot.z += 0.5f * dt * pdq.z;
        ps.worldRot.normalise();

        // Keep detached parts cleanly OUTSIDE the car's own body (never clip under the chassis!)
        const Matrix3 Rc = LiteQuatToMat(m_lite.rot);
        const Vector3 dCar = ps.worldPos - m_lite.pos;
        const Vector3 locP(Rc.GetColumn(0).dotProduct(dCar), Rc.GetColumn(1).dotProduct(dCar), Rc.GetColumn(2).dotProduct(dCar));
        const float padX = ps.halfRadius * 0.55f;
        const float padZ = ps.halfRadius * 0.55f;
        if (locP.x > m_lite.chassisMin.x - padX && locP.x < m_lite.chassisMax.x + padX &&
            locP.z > m_lite.chassisMin.z - padZ && locP.z < m_lite.chassisMax.z + padZ &&
            locP.y < m_lite.chassisMax.y + ps.halfHeight)
        {
            const float dFront = (m_lite.chassisMax.x + padX) - locP.x;
            const float dRear  = locP.x - (m_lite.chassisMin.x - padX);
            const float dRight = (m_lite.chassisMax.z + padZ) - locP.z;
            const float dLeft  = locP.z - (m_lite.chassisMin.z - padZ);
            const float mD = std::min(std::min(dFront, dRear), std::min(dRight, dLeft));
            Vector3 pushLocal = Vector3::ZERO;
            if (mD == dFront)      pushLocal.x = dFront;
            else if (mD == dRear)  pushLocal.x = -dRear;
            else if (mD == dRight) pushLocal.z = dRight;
            else                   pushLocal.z = -dLeft;
            const Vector3 pushWorld = Rc * pushLocal;
            ps.worldPos += pushWorld;
            const Vector3 pushN = pushWorld.normalisedCopy();
            const float vn = ps.worldVel.dotProduct(pushN);
            if (vn < 0.0f) ps.worldVel -= pushN * (vn * 1.15f);
        }

        // Rest cleanly ON TOP of asphalt, sidewalks, bridges & terrain (never sinks underground!)
        if (collisions)
        {
            const float gY = collisions->getSurfaceHeightAt(ps.worldPos.x, ps.worldPos.z, ps.worldPos.y + 1.8f);
            const float minY = gY + ps.halfHeight;
            if (ps.worldPos.y < minY)
            {
                ps.worldPos.y = minY;
                if (ps.worldVel.y < 0.0f) ps.worldVel.y = -ps.worldVel.y * 0.16f;
                ps.worldVel.x *= std::max(0.0f, 1.0f - dt * 5.2f);
                ps.worldVel.z *= std::max(0.0f, 1.0f - dt * 5.2f);
                ps.worldAngVel *= std::max(0.0f, 1.0f - dt * 6.5f);
            }
        }
    }

    // 9. Sync ar_nodes ONCE per render frame (keeps cameras, headlights, flares, mirrors, MP Cross-Play & wheels 100% live!)
    if (doUpdate)
    {
        SyncNodesFromLite();
        if (ar_blinker_mode != 0)
        {
            ar_blinker_timer += dt * static_cast<float>(std::max(1, num_steps));
            ar_blinker_phase = (std::fmod(ar_blinker_timer, 0.76f) < 0.38f);
        }
        else
        {
            ar_blinker_timer = 0.0f;
            ar_blinker_phase = false;
        }
        if (ar_beacons_on)
            ar_beacon_timer += dt * static_cast<float>(std::max(1, num_steps));
        else
            ar_beacon_timer = 0.0f;
    }
}

void Actor::SyncNodesFromLite()
{
    if (!m_lite.active || ar_num_nodes <= 0 || !ar_nodes)
        return;

    const Matrix3 R = LiteQuatToMat(m_lite.rot);
    const Vector3 fwd = R.GetColumn(0);
    const Vector3 up = R.GetColumn(1);

    float minX = 1e30f, minY = 1e30f, minZ = 1e30f;
    float maxX = -1e30f, maxY = -1e30f, maxZ = -1e30f;
    const Vector3 origin = ar_origin;

    // 1. Update all non-wheel chassis nodes cleanly from 6-DOF rigid pose
    for (int i = 0; i < ar_num_nodes; ++i)
    {
        if (m_lite.nodeIsWheel[i]) continue;
        node_t& n = ar_nodes[i];
        const Vector3 rWorld = R * m_lite.nodeLocalRest[i];
        n.AbsPosition = m_lite.pos + rWorld;
        n.RelPosition = n.AbsPosition - origin;
        n.Velocity = m_lite.vel + m_lite.angVel.crossProduct(rWorld);
        n.nd_has_ground_contact = false;
        n.nd_has_mesh_contact = false;
        const Vector3& ap = n.AbsPosition;
        minX = std::min(minX, ap.x);
        maxX = std::max(maxX, ap.x);
        minY = std::min(minY, ap.y);
        maxY = std::max(maxY, ap.y);
        minZ = std::min(minZ, ap.z);
        maxZ = std::max(maxZ, ap.z);
    }

    // 1b. Swing LITE-mode interactive commands2 doors/hatches around their hinges!
    for (const auto& cd : m_lite.cmdDoors)
    {
        if (cd.openAngle <= 0.002f) continue;
        const Vector3 axisLocal = cd.isHoodOrTrunk ? Vector3::UNIT_Z : Vector3::UNIT_Y;
        const Quaternion qLocal(Radian(cd.rotSign * cd.openAngle), axisLocal);
        for (int ni : cd.nodeIndices)
        {
            if (ni < 0 || ni >= ar_num_nodes) continue;
            const Vector3 relL = m_lite.nodeLocalRest[ni] - cd.hingeLocal;
            const Vector3 swungL = cd.hingeLocal + (qLocal * relL);
            const Vector3 rWorld = R * swungL;
            ar_nodes[ni].AbsPosition = m_lite.pos + rWorld;
            ar_nodes[ni].RelPosition = ar_nodes[ni].AbsPosition - origin;
        }
    }

    // 2. Update wheel hubs & tyre ring nodes from independent suspension travel + steering + forward-rolling spin!
    for (const auto& lw : m_lite.wheels)
    {
        if (lw.wheelIdx < 0 || lw.wheelIdx >= ar_num_wheels) continue;
        const auto& wh = ar_wheels[lw.wheelIdx];
        const float hubShiftUp = Math::Clamp(lw.compression - lw.compEq - m_tune_ride_height, -0.16f, 0.18f);
        const Vector3 hubLocal = lw.restHubLocal + Vector3(0.0f, hubShiftUp, 0.0f);
        const Vector3 hubWorld = m_lite.pos + R * hubLocal;

        // Steer rotation around chassis up: steerAngle > 0 turns RIGHT!
        const Quaternion qSteer(Radian(-lw.steerAngle), up);
        const Vector3 axWorld = (qSteer * (R * lw.restAxisLocal)).normalisedCopy();
        const Vector3 steeredFwd = (qSteer * fwd).normalisedCopy();
        // Strictly orthonormal right-handed wheel spin plane (wUp, wTang, axWorld):
        // wTang = axWorld x wUp guarantees wUp x wTang == +axWorld ALWAYS on BOTH left & right wheels!
        // This matches FlexWheelVisual's fixed triangle winding so tire treads & sidewalls are NEVER inside-out!
        Vector3 wUp = up - axWorld * up.dotProduct(axWorld);
        if (wUp.squaredLength() < 1e-5f) wUp = up;
        else wUp.normalise();
        Vector3 wTang = axWorld.crossProduct(wUp);
        if (wTang.squaredLength() < 1e-5f) wTang = steeredFwd;
        else wTang.normalise();
        const float spinSign = (wTang.dotProduct(steeredFwd) >= 0.0f) ? 1.0f : -1.0f;

        const Vector3 a0Pos = hubWorld + axWorld * lw.halfWidth;
        const Vector3 a1Pos = hubWorld - axWorld * lw.halfWidth;
        const Vector3 hubVel = m_lite.vel + m_lite.angVel.crossProduct(hubWorld - m_lite.pos);

        if (lw.axisNode0 >= 0 && lw.axisNode0 < ar_num_nodes)
        {
            ar_nodes[lw.axisNode0].AbsPosition = a0Pos;
            ar_nodes[lw.axisNode0].RelPosition = a0Pos - origin;
            ar_nodes[lw.axisNode0].Velocity = hubVel;
        }
        if (lw.axisNode1 >= 0 && lw.axisNode1 < ar_num_nodes)
        {
            ar_nodes[lw.axisNode1].AbsPosition = a1Pos;
            ar_nodes[lw.axisNode1].RelPosition = a1Pos - origin;
            ar_nodes[lw.axisNode1].Velocity = hubVel;
        }

        // Update tyre ring nodes so FlexWheelVisual rims & tires spin FORWARD smoothly in 100% exact lockstep!
        const int nRays = lw.numRays;
        int lowestNodeIdx = -1;
        float lowestNodeY = 1e30f;
        if (lw.baseNodeIdx >= 0 && nRays > 0)
        {
            const float stepAng = 6.2831853f / static_cast<float>(nRays);
            const bool hasDualRim = (wh.wh_num_rim_nodes == wh.wh_num_nodes);
            const float rimRad = (wh.wh_rim_radius > 0.04f) ? wh.wh_rim_radius : (lw.radius * 0.6f);
            for (int r = 0; r < nRays; ++r)
            {
                // Keep +r*stepAng strictly around +axWorld for outward triangle winding; spinSign rolls top +steeredFwd!
                const float ang = lw.spinAngle * spinSign + static_cast<float>(r) * stepAng;
                const Vector3 unitRadial = wTang * std::sin(ang) + wUp * std::cos(ang);
                const Vector3 radial = unitRadial * lw.radius;
                const Vector3 pOut = a0Pos + radial;
                const Vector3 pIn  = a1Pos + radial;
                node_t* nOut = (r * 2 < wh.wh_num_nodes) ? wh.wh_nodes[r * 2] : nullptr;
                node_t* nIn  = (r * 2 + 1 < wh.wh_num_nodes) ? wh.wh_nodes[r * 2 + 1] : nullptr;
                if (!nOut || !nIn) break;
                nOut->AbsPosition = pOut;
                nOut->RelPosition = pOut - origin;
                nOut->Velocity = hubVel;
                nOut->nd_has_ground_contact = false;
                nOut->nd_has_mesh_contact = false;
                nIn->AbsPosition = pIn;
                nIn->RelPosition = pIn - origin;
                nIn->Velocity = hubVel;
                nIn->nd_has_ground_contact = false;
                nIn->nd_has_mesh_contact = false;
                if (hasDualRim && wh.wh_rim_nodes[r * 2] && wh.wh_rim_nodes[r * 2 + 1])
                {
                    const Vector3 rimRadial = unitRadial * rimRad;
                    node_t* rOut = wh.wh_rim_nodes[r * 2];
                    node_t* rIn  = wh.wh_rim_nodes[r * 2 + 1];
                    rOut->AbsPosition = a0Pos + rimRadial;
                    rOut->RelPosition = rOut->AbsPosition - origin;
                    rOut->Velocity = hubVel;
                    rIn->AbsPosition = a1Pos + rimRadial;
                    rIn->RelPosition = rIn->AbsPosition - origin;
                    rIn->Velocity = hubVel;
                }
                if (pOut.y < lowestNodeY) { lowestNodeY = pOut.y; lowestNodeIdx = nOut->pos; }
                minX = std::min(minX, pOut.x);
                maxX = std::max(maxX, pOut.x);
                minY = std::min(minY, pOut.y);
                maxY = std::max(maxY, pOut.y);
                minZ = std::min(minZ, pOut.z);
                maxZ = std::max(maxZ, pOut.z);
            }
        }

        ar_wheels[lw.wheelIdx].wh_speed = lw.omega * lw.radius;
        ar_wheels[lw.wheelIdx].wh_avg_speed = lw.omega * lw.radius;
        // Mark contact/slip strictly on the ACTUALLY lowest ring node WITHOUT distorting its vertex position!
        node_t* contactNode = (lowestNodeIdx >= 0 && lowestNodeIdx < ar_num_nodes)
            ? &ar_nodes[lowestNodeIdx]
            : ((wh.wh_num_nodes > 0) ? wh.wh_nodes[0] : nullptr);
        if (contactNode)
        {
            contactNode->nd_has_ground_contact = lw.grounded;
            contactNode->nd_last_collision_gm = lw.contactGm;
            contactNode->nd_last_collision_slip = Vector3(lw.slipMag, 0.0f, 0.0f);
            contactNode->nd_avg_collision_slip = lw.avgSlip;
        }
    }

    m_avg_node_position = m_lite.pos;
    ar_bounding_box = AxisAlignedBox(
        Vector3(minX, minY, minZ) - BOUNDING_BOX_PADDING,
        Vector3(maxX, maxY, maxZ) + BOUNDING_BOX_PADDING);
    UpdatePhysicsOrigin();
}

void Actor::UpdateLiteFlexBodies(float /*dtVis*/)
{
    if (!m_lite.partsBuilt || m_lite.parts.size() != ar_flexbodies.size())
        BuildLitePartTable();

    int reskinned = 0;
    const Matrix3 R = LiteQuatToMat(m_lite.rot);
    const Vector3 right = R.GetColumn(2);

    // Track FlexBodies affected by open/animating LITE commands2 doors (0 CPU cost when closed!)
    std::vector<uint8_t> fbCmdDoorActive(ar_flexbodies.size(), 0);
    for (auto& cd : m_lite.cmdDoors)
    {
        if (cd.openAngle > 0.002f || std::fabs(cd.openAngVel) > 0.005f || cd.needsCloseReskin)
        {
            for (int fi : cd.flexBodyIndices)
            {
                if (fi >= 0 && fi < static_cast<int>(fbCmdDoorActive.size()))
                    fbCmdDoorActive[fi] = 1;
            }
            if (cd.openAngle <= 0.002f && std::fabs(cd.openAngVel) <= 0.005f)
                cd.needsCloseReskin = false;
        }
    }

    // 1. Update rigid anchor transforms (ZERO per-vertex skinning on normal frames!)
    for (size_t i = 0; i < ar_flexbodies.size(); ++i)
    {
        auto& fb = ar_flexbodies[i];
        auto& ps = m_lite.parts[i];

        if (ps.detached)
        {
            const Matrix3 detR = LiteQuatToMat(ps.worldRot);
            fb.SetFrameTransform(ps.worldPos + detR * ps.frameOffsetFromCenter, detR);
            continue;
        }

        // Rigid anchor update (reskin ONLY FlexBodies currently swinging via LITE commands2 doors!)
        const float thresh = fbCmdDoorActive[i] ? 0.0005f : 10.0f;
        if (fb.ComputeAdaptive(*this, thresh))
            ++reskinned;

        // Apply zero-CPU downward sag rotation for damaged bumpers (auto-signed so front & rear always sag DOWNWARD!)
        float sag = 0.0f;
        if ((ps.kind == LitePartState::PART_FRONT_BUMPER || ps.kind == LitePartState::PART_REAR_BUMPER) && ps.sagAngle > 0.005f)
            sag = ((ps.centerLocal.x >= ps.hingeLocal.x) ? -1.0f : 1.0f) * ps.sagAngle;

        if (std::fabs(sag) > 0.005f)
        {
            const Vector3 pivotWorld = m_lite.pos + R * ps.hingeLocal;
            const Quaternion qHinge(Radian(sag), right);
            const Matrix3 Rh = LiteQuatToMat(qHinge);
            const Vector3 newOrigin = pivotWorld + Rh * (fb.GetFrameOrigin() - pivotWorld);
            const Matrix3& fbB = fb.GetFrameBasis();
            Matrix3 newBasis;
            newBasis.SetColumn(0, Rh * fbB.GetColumn(0));
            newBasis.SetColumn(1, Rh * fbB.GetColumn(1));
            newBasis.SetColumn(2, Rh * fbB.GetColumn(2));
            fb.SetFrameTransform(newOrigin, newBasis);
        }
    }

    // 2. Apply queued minimal corner dents ONCE per impact (0.000 ms on normal frames!)
    if (!m_lite.pendingDents.empty())
    {
        for (const auto& dent : m_lite.pendingDents)
        {
            const Vector3 hitWorld = m_lite.pos + R * dent.hitLocal;
            const Vector3 inwardWorld = R * dent.inwardLocal;
            for (size_t i = 0; i < ar_flexbodies.size(); ++i)
            {
                if (i < m_lite.parts.size() && m_lite.parts[i].detached)
                    continue;
                if (ar_flexbodies[i].ApplyLiteImpactDent(hitWorld, inwardWorld, dent.radius, dent.maxDepth, dent.intensity))
                    ++reskinned;
            }
        }
        m_lite.pendingDents.clear();
    }

    m_last_flex_reskin_count = reskinned;
    StepPanelHingesAndApply(1.0f / 60.0f);
    for (auto& wv : ar_wheel_visuals)
        wv.UpdateTire(*this);
}

void Actor::ResolveLiteInterActorCollision(Actor& other, float /*dt*/, InterActorImpactAccum* outImpact)
{
    if (!m_lite.active || ar_state != ActorState::LOCAL_SIMULATED)
        return;
    if (!ar_bounding_box.intersects(other.ar_bounding_box))
        return;

    // Build exact Oriented Bounding Box (OBB) of `other` in its live chassis frame (oFwd, oUp, oRight)
    // so rotated vehicles NEVER have a giant world-space AABB "invisible shell" blocking close approach!
    Vector3 oCenter = other.GetOrbitCenter();
    Vector3 oFwd(1.0f, 0.0f, 0.0f);
    Vector3 oUp(0.0f, 1.0f, 0.0f);
    Vector3 oRight(0.0f, 0.0f, 1.0f);
    Vector3 oMinL(1e9f, 1e9f, 1e9f);
    Vector3 oMaxL(-1e9f, -1e9f, -1e9f);

    if (other.m_lite.active)
    {
        const Matrix3 oR = LiteQuatToMat(other.m_lite.rot);
        oCenter = other.m_lite.pos;
        oFwd = oR.GetColumn(0);
        oUp = oR.GetColumn(1);
        oRight = oR.GetColumn(2);
        oMinL = other.m_lite.chassisMin;
        oMaxL = other.m_lite.chassisMax;
    }
    else
    {
        oFwd = other.GetDirection();
        oUp = other.GetUp();
        if (oFwd.squaredLength() < 1e-6f) oFwd = Vector3::UNIT_X; else oFwd.normalise();
        oUp = oUp - oFwd * oUp.dotProduct(oFwd);
        if (oUp.squaredLength() < 1e-6f)
            oUp = (std::fabs(oFwd.y) < 0.9f) ? Vector3::UNIT_Y : Vector3::UNIT_Z;
        oUp.normalise();
        oRight = oFwd.crossProduct(oUp);
        if (oRight.squaredLength() < 1e-6f) oRight = Vector3::UNIT_Z; else oRight.normalise();
        oUp = oRight.crossProduct(oFwd);
        oUp.normalise();

        if (other.ar_nodes && other.ar_num_nodes > 0)
        {
            for (int i = 0; i < other.ar_num_nodes; ++i)
            {
                const node_t& n = other.ar_nodes[i];
                if (n.nd_cinecam_node) continue;
                const Vector3 rel = n.AbsPosition - oCenter;
                // Filter exploded/detached flyaway nodes (> 12.5m from center) so they never bloat OBB
                if (rel.squaredLength() > 156.25f) continue;
                const float lx = rel.dotProduct(oFwd);
                const float ly = rel.dotProduct(oUp);
                const float lz = rel.dotProduct(oRight);
                if (lx < oMinL.x) oMinL.x = lx;
                if (lx > oMaxL.x) oMaxL.x = lx;
                if (ly < oMinL.y) oMinL.y = ly;
                if (ly > oMaxL.y) oMaxL.y = ly;
                if (lz < oMinL.z) oMinL.z = lz;
                if (lz > oMaxL.z) oMaxL.z = lz;
            }
        }
        if (oMinL.x > oMaxL.x || oMinL.y > oMaxL.y || oMinL.z > oMaxL.z)
        {
            // Fallback to tight AABB
            oFwd = Vector3::UNIT_X; oUp = Vector3::UNIT_Y; oRight = Vector3::UNIT_Z;
            oCenter = Vector3::ZERO;
            oMinL = other.ar_bounding_box.getMinimum() + BOUNDING_BOX_PADDING;
            oMaxL = other.ar_bounding_box.getMaximum() - BOUNDING_BOX_PADDING;
        }
    }

    const Vector3 oVel = other.m_lite.active ? other.m_lite.vel :
        (other.ar_num_nodes > 0 ? other.ar_nodes[0].Velocity : Vector3::ZERO);

    const Matrix3 R = LiteQuatToMat(m_lite.rot);
    Vector3 totalPush = Vector3::ZERO;
    int hits = 0;
    for (const Vector3& lp : m_lite.hullPointsLocal)
    {
        const Vector3 rWorld = R * lp;
        const Vector3 wp = m_lite.pos + rWorld;
        const Vector3 rel = wp - oCenter;
        const float lx = rel.dotProduct(oFwd);
        if (lx < oMinL.x || lx > oMaxL.x) continue;
        const float lz = rel.dotProduct(oRight);
        if (lz < oMinL.z || lz > oMaxL.z) continue;
        const float ly = rel.dotProduct(oUp);
        if (ly < oMinL.y || ly > oMaxL.y) continue;

        float minExit = lx - oMinL.x; Vector3 normal = -oFwd;
        float t = oMaxL.x - lx; if (t < minExit) { minExit = t; normal = oFwd; }
        t = lz - oMinL.z;       if (t < minExit) { minExit = t; normal = -oRight; }
        t = oMaxL.z - lz;       if (t < minExit) { minExit = t; normal = oRight; }
        t = oMaxL.y - ly;       if (t < minExit) { minExit = t; normal = oUp; }
        if (m_lite.pos.y < oCenter.y - 0.45f)
        {
            t = ly - oMinL.y;
            if (t < minExit) { minExit = t; normal = -oUp; }
        }

        hits++;
        totalPush += normal * std::min(minExit, 0.12f);

        const Vector3 vRel = (m_lite.vel + m_lite.angVel.crossProduct(rWorld)) - oVel;
        const float vN = vRel.dotProduct(normal);
        if (vN < 0.0f)
        {
            const Vector3 rxn = rWorld.crossProduct(normal);
            const Vector3 invIrxn = LiteApplyInvInertiaWorld(R, m_lite.invInertiaLocal, rxn);
            const float denom = m_lite.invMass + normal.dotProduct(invIrxn.crossProduct(rWorld));
            const float jn = -vN / std::max(1e-6f, denom); // e = 0.0: zero-bounce vehicle impact!
            m_lite.vel += normal * (jn * m_lite.invMass);
            m_lite.angVel += invIrxn * jn;
            RecordLiteImpact(lp, wp, normal, -vN);
            if (outImpact && jn > 1e-4f)
            {
                const Vector3 impToOther = -normal * jn;
                outImpact->impulseToOther += impToOther;
                outImpact->impulseToHit -= impToOther;
                outImpact->weightedPos += wp * jn;
                outImpact->weightSum += jn;
                if (-vN > outImpact->maxClosingSpeed)
                    outImpact->maxClosingSpeed = -vN;
                outImpact->hitCount++;
            }
        }
    }
    if (hits > 0)
        m_lite.pos += totalPush * (0.5f / static_cast<float>(hits));
}

void Actor::ApplyLiteExternalForceAtNode(int nodeIdx, const Vector3& force, float dt)
{
    if (!m_lite.active || ar_state != ActorState::LOCAL_SIMULATED || dt <= 0.0f)
        return;
    if (!ar_nodes || nodeIdx < 0 || nodeIdx >= ar_num_nodes)
        return;

    const Vector3 imp = force * dt;
    const float maxImp = m_lite.mass * 1.5f;
    Vector3 clampedImp = imp;
    const float impSq = clampedImp.squaredLength();
    if (impSq > maxImp * maxImp)
        clampedImp *= (maxImp / std::sqrt(impSq));

    const Matrix3 R = LiteQuatToMat(m_lite.rot);
    const Vector3 rWorld = ar_nodes[nodeIdx].AbsPosition - m_lite.pos;
    m_lite.vel += clampedImp * m_lite.invMass;
    const Vector3 angImp = LiteApplyInvInertiaWorld(R, m_lite.invInertiaLocal, rWorld.crossProduct(clampedImp));
    m_lite.angVel += angImp;
    const float wSq = m_lite.angVel.squaredLength();
    if (wSq > 36.0f)
        m_lite.angVel *= (6.0f / std::sqrt(wSq));
}

bool Actor::ApplyRemoteImpactImpulse(const Vector3& worldPos, const Vector3& impulseWorld, float impactSpeed, float attackerMass)
{
    if (ar_state != ActorState::LOCAL_SIMULATED || !ar_nodes || ar_num_nodes <= 0)
        return false;
    if (!std::isfinite(worldPos.x) || !std::isfinite(worldPos.y) || !std::isfinite(worldPos.z) ||
        !std::isfinite(impulseWorld.x) || !std::isfinite(impulseWorld.y) || !std::isfinite(impulseWorld.z) ||
        !std::isfinite(impactSpeed) || !std::isfinite(attackerMass))
        return false;

    const float impMagRaw = impulseWorld.length();
    if (impMagRaw < 50.0f || impactSpeed < 1.5f)
        return false;

    const float clampedSpeed = Math::Clamp(impactSpeed, 1.5f, 45.0f);
    const float myMass = std::max(350.0f, m_lite.active ? m_lite.mass : (ar_total_mass > 100.0f ? ar_total_mass : 1500.0f));
    const float attMass = Math::Clamp(attackerMass, 250.0f, 35000.0f);
    // Physical momentum ceiling: never exceed inelastic collision momentum transfer for (attMass, myMass, clampedSpeed)
    const float reducedMass = (attMass * myMass) / (attMass + myMass);
    const float maxPhysImp = std::min(160000.0f, std::max(myMass * 14.0f, reducedMass * clampedSpeed * 1.45f));
    const float impMag = std::min(impMagRaw, maxPhysImp);
    const Vector3 impDir = impulseWorld / impMagRaw;
    const Vector3 clampedImpulse = impDir * impMag;

    // 1. LITE 120 Hz rigid-body receiver
    if (m_lite.active)
    {
        const float distToCenter = (worldPos - m_lite.pos).length();
        if (distToCenter > 10.5f)
            return false;
        const Matrix3 R = LiteQuatToMat(m_lite.rot);
        const Vector3 rx = R.GetColumn(0), ry = R.GetColumn(1), rz = R.GetColumn(2);
        const Vector3 rel = worldPos - m_lite.pos;
        const Vector3 lp(
            Math::Clamp(rx.dotProduct(rel), m_lite.chassisMin.x, m_lite.chassisMax.x),
            Math::Clamp(ry.dotProduct(rel), m_lite.chassisMin.y, m_lite.chassisMax.y),
            Math::Clamp(rz.dotProduct(rel), m_lite.chassisMin.z, m_lite.chassisMax.z));
        const Vector3 rWorld = R * lp;
        const Vector3 snappedWorld = m_lite.pos + rWorld;

        Vector3 dv = clampedImpulse * m_lite.invMass;
        const float dvSq = dv.squaredLength();
        if (dvSq > 196.0f) // <= 14 m/s
            dv *= (14.0f / std::sqrt(dvSq));
        m_lite.vel += dv;

        const Vector3 angImp = LiteApplyInvInertiaWorld(R, m_lite.invInertiaLocal, rWorld.crossProduct(clampedImpulse * 0.65f));
        m_lite.angVel += angImp;
        const float wSq = m_lite.angVel.squaredLength();
        if (wSq > 36.0f)
            m_lite.angVel *= (6.0f / std::sqrt(wSq));

        RecordLiteImpact(lp, snappedWorld, impDir, clampedSpeed);
        return true;
    }

    // 2. FULL 2000 Hz soft-body receiver: snap contact point to nearest exterior chassis node
    //    so network RTT (~150-220ms) never causes a real hit to miss the body shell!
    int nearestIdx = -1;
    float nearestDistSq = 1e30f;
    for (int i = 0; i < ar_num_nodes; ++i)
    {
        const node_t& n = ar_nodes[i];
        if (n.nd_cinecam_node || n.nd_immovable) continue;
        const float d2 = n.AbsPosition.squaredDistance(worldPos);
        if (d2 < nearestDistSq)
        {
            nearestDistSq = d2;
            nearestIdx = i;
        }
    }
    // Reject stale/wildly missed impact packets (> 4.5m from any node)
    if (nearestIdx < 0 || nearestDistSq > 20.25f)
        return false;

    const Vector3 hitCenter = (nearestDistSq > 0.09f) ? ar_nodes[nearestIdx].AbsPosition : worldPos;
    const float deformRadius = 1.35f;
    const float invRadius = 1.0f / deformRadius;

    // Collect localized impact nodes within deformRadius and sum mass-weighted falloff
    float localMassWeightSum = 0.0f;
    float totalDynMass = 0.0f;
    for (int i = 0; i < ar_num_nodes; ++i)
    {
        const node_t& n = ar_nodes[i];
        if (n.nd_immovable || n.nd_cinecam_node) continue;
        const float nm = std::max(5.0f, n.mass);
        totalDynMass += nm;
        const float d = n.AbsPosition.distance(hitCenter);
        if (d < deformRadius)
        {
            const float u = 1.0f - d * invRadius;
            const float w = u * u;
            localMassWeightSum += nm * w;
        }
    }
    if (totalDynMass < 10.0f)
        return false;

    // Split impulse into:
    //  - 38% whole-chassis momentum transfer (realistic knockback / spin)
    //  - 62% localized soft-body denting impulse (authentic 2000 Hz beam plastic crumple!)
    const float bodyDvMag = std::min(10.0f, (impMag * 0.38f) / totalDynMass);
    const Vector3 bodyDv = impDir * bodyDvMag;

    // Peak local node delta-V scales with impactSpeed and reduced mass ratio so 55 km/h T-bone
    // produces authentic deep crumpling without ever exploding beams!
    const float massRatio = Math::Clamp(attMass / (attMass + myMass), 0.25f, 0.85f);
    const float targetLocalPeakDv = Math::Clamp(
        std::max(clampedSpeed * massRatio * 1.35f, (localMassWeightSum > 1.0f ? (impMag * 0.62f) / localMassWeightSum : 0.0f)),
        2.0f,
        17.5f);

    for (int i = 0; i < ar_num_nodes; ++i)
    {
        node_t& n = ar_nodes[i];
        if (n.nd_immovable || n.nd_cinecam_node) continue;
        Vector3 dv = bodyDv;
        const float d = n.AbsPosition.distance(hitCenter);
        if (d < deformRadius)
        {
            const float u = 1.0f - d * invRadius;
            const float w = u * u;
            dv += impDir * (targetLocalPeakDv * w);
            if (w > 0.20f && clampedSpeed > 3.5f)
                n.nd_damaged = true;
        }
        n.Velocity += dv;
    }

    return true;
}

void Actor::GetLiteDamageZones(float outZones[9], float& outEngine) const
{
    outZones[0] = m_lite.dmgFront;
    outZones[1] = m_lite.dmgFront * 0.85f;
    outZones[2] = m_lite.dmgRoof;
    outZones[3] = m_lite.dmgRear * 0.85f;
    outZones[4] = m_lite.dmgRear;
    outZones[5] = std::max(m_lite.dmgLeft, m_lite.dmgFront * 0.35f);
    outZones[6] = std::max(m_lite.dmgRight, m_lite.dmgFront * 0.35f);
    outZones[7] = std::max(m_lite.dmgLeft * 0.8f, m_lite.dmgRear * 0.35f);
    outZones[8] = std::max(m_lite.dmgRight * 0.8f, m_lite.dmgRear * 0.35f);
    outEngine = m_lite.dmgEngine;
}

int Actor::GetLiteDetachedPartCount() const
{
    int cnt = 0;
    for (const auto& ps : m_lite.parts)
        if (ps.detached) ++cnt;
    return cnt;
}

bool Actor::IsLiteHoodPopped() const
{
    for (const auto& ps : m_lite.parts)
        if (ps.kind == LitePartState::PART_HOOD && ps.openAngle > 0.10f)
            return true;
    return false;
}

// ============================================================================
// Live Configurator Tuning + Universal Hinged Interactive Panels (FULL & LITE)
// ============================================================================
void Actor::SetTuning(float powerMul, float gripMul, float suspStiffMul, float rideHeightMeters)
{
    m_tune_power_mul = Math::Clamp(powerMul, 0.50f, 2.50f);
    m_tune_grip_mul = Math::Clamp(gripMul, 0.60f, 1.60f);
    m_tune_susp_mul = Math::Clamp(suspStiffMul, 0.60f, 1.80f);
    m_tune_ride_height = Math::Clamp(rideHeightMeters, -0.08f, 0.12f);
    m_step_limits_dirty = true;

    if (!m_tune_bases_captured && ar_nodes && ar_beams)
    {
        m_tune_bases_captured = true;
        m_tune_base_tyre_fric.clear();
        for (int i = 0; i < ar_num_nodes; ++i)
        {
            if (ar_nodes[i].nd_tyre_node)
                m_tune_base_tyre_fric.push_back({i, ar_nodes[i].friction_coef});
        }
        m_tune_base_shocks.clear();
        for (int i = 0; i < ar_num_beams; ++i)
        {
            const auto& b = ar_beams[i];
            if (b.bounded == SHOCK1 || b.bounded == SHOCK2 || b.bounded == SHOCK3)
                m_tune_base_shocks.push_back({i, b.k, b.d, b.refL});
        }
    }

    // Apply live grip & suspension tuning to FULL 2000 Hz soft-body nodes & shock beams!
    if (ar_nodes)
    {
        for (const auto& kv : m_tune_base_tyre_fric)
            if (kv.first >= 0 && kv.first < ar_num_nodes)
                ar_nodes[kv.first].friction_coef = kv.second * m_tune_grip_mul;
    }
    if (ar_beams)
    {
        const float dampScale = std::sqrt(m_tune_susp_mul);
        for (const auto& sb : m_tune_base_shocks)
        {
            if (sb.beamIdx < 0 || sb.beamIdx >= ar_num_beams) continue;
            auto& b = ar_beams[sb.beamIdx];
            if (b.bm_broken || b.bm_disabled) continue;
            b.k = sb.k * m_tune_susp_mul;
            b.d = sb.d * dampScale;
            // Adjust suspension shock rest length cleanly for ride height (clamped safely within shock bounds!)
            if (sb.refL > 0.05f && b.p1 && b.p2)
            {
                const float dy = std::fabs(b.p1->RelPosition.y - b.p2->RelPosition.y);
                const float len = (b.p1->RelPosition - b.p2->RelPosition).length();
                if (len > 1e-4f && (dy / len) > 0.35f)
                {
                    const float targetL = Math::Clamp(sb.refL + m_tune_ride_height, sb.refL * 0.72f, sb.refL * 1.35f);
                    b.L = targetL;
                }
            }
        }
    }
}

void Actor::StepPanelHingesAndApply(float dtVis)
{
    if (ar_flexbodies.empty())
        return;
    if (!m_lite.partsBuilt || m_lite.parts.size() != ar_flexbodies.size())
        BuildLitePartTable();

    Vector3 chassisPos, fwd, up, right, curVel;
    if (m_lite.active)
    {
        chassisPos = m_lite.pos;
        const Matrix3 R = LiteQuatToMat(m_lite.rot);
        fwd = R.GetColumn(0);
        up = R.GetColumn(1);
        right = R.GetColumn(2);
        curVel = m_lite.vel;
    }
    else
    {
        chassisPos = GetOrbitCenter();
        fwd = GetDirection();
        if (fwd.squaredLength() < 1e-4f) fwd = Vector3(-1.0f, 0.0f, 0.0f);
        else fwd.normalise();
        up = GetUp();
        if (up.squaredLength() < 1e-4f) up = Vector3::UNIT_Y;
        else up.normalise();
        right = fwd.crossProduct(up);
        if (right.squaredLength() < 1e-4f) right = Vector3::UNIT_Z;
        else right.normalise();
        up = right.crossProduct(fwd).normalisedCopy();
        curVel = (ar_num_nodes > 0 && ar_nodes) ? ar_nodes[0].Velocity : Vector3::ZERO;
    }

    const float dt = Math::Clamp(dtVis, 0.004f, 0.05f);
    const Vector3 accel = (curVel - m_prev_panel_vel) / dt;
    m_prev_panel_vel = curVel;
    const float fwdAccel = Math::Clamp(accel.dotProduct(fwd), -25.0f, 25.0f);
    const float latAccel = Math::Clamp(accel.dotProduct(right), -25.0f, 25.0f);
    const float fwdSpd = std::max(0.0f, curVel.dotProduct(fwd));

    Matrix3 R;
    R.SetColumn(0, fwd);
    R.SetColumn(1, up);
    R.SetColumn(2, right);

    for (size_t i = 0; i < ar_flexbodies.size() && i < m_lite.parts.size(); ++i)
    {
        auto& ps = m_lite.parts[i];
        if (ps.detached)
            continue;

        bool wantOpen = false;
        bool crashPopped = false;
        float targetOpen = 0.0f;
        float maxOpen = 0.85f;
        float dynTorque = 0.0f;
        Vector3 hingeAxis = right;
        float rotSign = 1.0f;

        const Vector3 leverLocal = ps.centerLocal - ps.hingeLocal;
        if (ps.kind == LitePartState::PART_HOOD)
        {
            wantOpen = (m_panel_open_mask & 1u) != 0;
            const bool poppedByCrash = (m_lite.active && m_lite.dmgFront > 0.24f);
            if (wantOpen)
            {
                targetOpen = Math::Clamp(0.76f + fwdSpd * 0.008f, 0.72f, 0.96f);
                dynTorque = fwdAccel * 0.08f + fwdSpd * 0.03f;
            }
            else if (poppedByCrash)
            {
                // Popped latch bounces up on impact, then GRAVITY drops the hood back down onto the engine bay!
                // Only stays barely ajar (~2-4 deg) when stopped; wind lifts gently at speed and gravity lowers it on braking/stop.
                crashPopped = true;
                const float windLift = std::max(0.0f, fwdSpd - 9.0f) * 0.011f;
                targetOpen = Math::Clamp(0.03f + m_lite.dmgFront * 0.04f + windLift, 0.03f, 0.36f);
                dynTorque = -fwdAccel * 0.04f;
            }
            maxOpen = 1.02f;
            hingeAxis = right;
            // Right-hand rule around +right (0,0,1): +angle lifts lever.x > 0 UPWARD (+Y), -angle lifts lever.x < 0 UPWARD (+Y)!
            rotSign = (leverLocal.x >= 0.0f) ? 1.0f : -1.0f;
        }
        else if (ps.kind == LitePartState::PART_TRUNK)
        {
            wantOpen = (m_panel_open_mask & 2u) != 0;
            const bool poppedByCrash = (m_lite.active && m_lite.dmgRear > 0.28f);
            if (wantOpen)
            {
                targetOpen = 0.82f;
                dynTorque = -fwdAccel * 0.07f;
            }
            else if (poppedByCrash)
            {
                crashPopped = true;
                targetOpen = Math::Clamp(0.03f + m_lite.dmgRear * 0.045f, 0.03f, 0.12f);
            }
            maxOpen = 1.05f;
            hingeAxis = right;
            rotSign = (leverLocal.x >= 0.0f) ? 1.0f : -1.0f;
        }
        else if (ps.kind == LitePartState::PART_DOOR_LEFT)
        {
            wantOpen = (m_panel_open_mask & 4u) != 0;
            if (wantOpen)
            {
                targetOpen = 0.96f;
                dynTorque = -fwdAccel * 0.09f - latAccel * 0.08f;
            }
            maxOpen = 1.15f;
            hingeAxis = up;
            // Auto-verify outward swing (-Z for left door): (0,1,0) x leverLocal has Z = -leverLocal.x
            const float swingZ = -leverLocal.x;
            rotSign = (swingZ < 0.0f) ? 1.0f : -1.0f;
        }
        else if (ps.kind == LitePartState::PART_DOOR_RIGHT)
        {
            wantOpen = (m_panel_open_mask & 8u) != 0;
            if (wantOpen)
            {
                targetOpen = 0.96f;
                dynTorque = -fwdAccel * 0.09f + latAccel * 0.08f;
            }
            maxOpen = 1.15f;
            hingeAxis = up;
            // Auto-verify outward swing (+Z for right door)
            const float swingZ = -leverLocal.x;
            rotSign = (swingZ > 0.0f) ? 1.0f : -1.0f;
        }
        else
        {
            continue;
        }

        if (targetOpen > 0.005f || ps.openAngle > 0.004f || std::fabs(ps.openAngVel) > 0.01f)
        {
            // Smooth gas-strut / hydraulic damping (critically damped — zero snappy jump when opening hoods/trunks/doors in Walk Mode!)
            const float stiffness = crashPopped ? 14.0f : (wantOpen ? 10.5f : 15.0f);
            const float damping = crashPopped ? 3.2f : (wantOpen ? 6.4f : 7.8f);
            const float acc = (targetOpen - ps.openAngle) * stiffness - ps.openAngVel * damping + dynTorque;
            ps.openAngVel += acc * dt;
            ps.openAngle += ps.openAngVel * dt;
            if (crashPopped && ps.openAngle < targetOpen)
            {
                ps.openAngle = targetOpen;
                ps.openAngVel = (ps.openAngVel < -0.35f) ? (-ps.openAngVel * 0.22f) : 0.0f;
            }
            else if (ps.openAngle < 0.0f)
            {
                ps.openAngle = 0.0f;
                ps.openAngVel = 0.0f;
            }
            else if (ps.openAngle > maxOpen)
            {
                ps.openAngle = maxOpen;
                ps.openAngVel *= -0.15f;
            }
            if (!wantOpen && targetOpen <= 0.005f && ps.openAngle < 0.012f && std::fabs(ps.openAngVel) < 0.25f)
            {
                ps.openAngle = 0.0f;
                ps.openAngVel = 0.0f;
            }
        }

        if (ps.openAngle > 0.004f)
        {
            auto& fb = ar_flexbodies[i];
            const Vector3 pivotWorld = chassisPos + R * ps.hingeLocal;
            const Quaternion qHinge(Radian(rotSign * ps.openAngle), hingeAxis);
            const Matrix3 Rh = LiteQuatToMat(qHinge);
            const Vector3 newOrigin = pivotWorld + Rh * (fb.GetFrameOrigin() - pivotWorld);
            const Matrix3& fbB = fb.GetFrameBasis();
            Matrix3 newBasis;
            newBasis.SetColumn(0, Rh * fbB.GetColumn(0));
            newBasis.SetColumn(1, Rh * fbB.GetColumn(1));
            newBasis.SetColumn(2, Rh * fbB.GetColumn(2));
            fb.SetFrameTransform(newOrigin, newBasis);
        }
    }

    // Advance LITE-mode commands2 doors/hatches spring-damper animation
    if (m_lite.active)
    {
        bool anyDoorMoved = false;
        for (auto& cd : m_lite.cmdDoors)
        {
            const float target = cd.isOpen ? (cd.isHoodOrTrunk ? 0.80f : 0.96f) : 0.0f;
            if (target > 0.005f || cd.openAngle > 0.004f || std::fabs(cd.openAngVel) > 0.01f)
            {
                const float stiffness = cd.isOpen ? 24.0f : 34.0f;
                const float damping = cd.isOpen ? 5.2f : 7.2f;
                const float acc = (target - cd.openAngle) * stiffness - cd.openAngVel * damping;
                cd.openAngVel += acc * dt;
                cd.openAngle += cd.openAngVel * dt;
                if (cd.openAngle < 0.0f) { cd.openAngle = 0.0f; cd.openAngVel = 0.0f; cd.needsCloseReskin = true; }
                else if (cd.openAngle > 1.15f) { cd.openAngle = 1.15f; cd.openAngVel *= -0.15f; }
                if (!cd.isOpen && cd.openAngle < 0.012f && std::fabs(cd.openAngVel) < 0.25f)
                {
                    cd.openAngle = 0.0f;
                    cd.openAngVel = 0.0f;
                    cd.needsCloseReskin = true;
                }
                anyDoorMoved = true;
            }
        }
        if (anyDoorMoved)
            SyncNodesFromLite();
    }
}

std::vector<Actor::InteractivePartInfo> Actor::GetInteractiveParts() const
{
    std::vector<InteractivePartInfo> out;
    if (ar_num_nodes <= 0 || !ar_nodes)
        return out;

    // Ensure part table exists even in FULL mode!
    if (!m_lite.partsBuilt && !ar_flexbodies.empty())
        const_cast<Actor*>(this)->BuildLitePartTable();

    Vector3 chassisPos, fwd, up, right;
    if (m_lite.active)
    {
        chassisPos = m_lite.pos;
        const Matrix3 R = LiteQuatToMat(m_lite.rot);
        fwd = R.GetColumn(0); up = R.GetColumn(1); right = R.GetColumn(2);
    }
    else
    {
        chassisPos = GetOrbitCenter();
        fwd = GetDirection();
        if (fwd.squaredLength() < 1e-4f) fwd = Vector3(-1.0f, 0.0f, 0.0f);
        else fwd.normalise();
        up = GetUp();
        if (up.squaredLength() < 1e-4f) up = Vector3::UNIT_Y;
        else up.normalise();
        right = fwd.crossProduct(up);
        if (right.squaredLength() < 1e-4f) right = Vector3::UNIT_Z;
        else right.normalise();
        up = right.crossProduct(fwd).normalisedCopy();
    }
    Matrix3 R;
    R.SetColumn(0, fwd);
    R.SetColumn(1, up);
    R.SetColumn(2, right);

    // 1. Existing commands2 interactive door/hatch/cab pairs (in FULL mode, with real 3D handle positions!)
    //    Track which body zones are already controlled by real commands2 so section #2 NEVER spawns duplicate
    //    synthetic panel_* triggers that tear inner panels apart or flip pickup tailgates upward!
    bool cmdCoveredKind[7] = {};
    std::vector<Vector3> cmdHandlePositions;
    for (size_t ci = 0; ci < ar_command_pairs.size(); ++ci)
    {
        const auto& cp = ar_command_pairs[ci];
        if (cp.isRotator || cp.beamRefs.empty()) continue;
        std::string lowDesc = LiteToLower(cp.description);
        // Only show body access controls (doors, hood, trunk, tailgate, cab, hatch, ramp) as 3D walk handles!
        const bool isBodyAccess =
            lowDesc.find("door") != std::string::npos || lowDesc.find("hood") != std::string::npos ||
            lowDesc.find("bonnet") != std::string::npos ||
            lowDesc.find("trunk") != std::string::npos || lowDesc.find("boot") != std::string::npos ||
            lowDesc.find("tail") != std::string::npos || lowDesc.find("gate") != std::string::npos ||
            lowDesc.find("hatch") != std::string::npos || lowDesc.find("bed") != std::string::npos ||
            lowDesc.find("cab") != std::string::npos || lowDesc.find("ramp") != std::string::npos;
        if (!isBodyAccess) continue;

        Vector3 handlePos = Vector3::ZERO;
        int cnt = 0;
        // Prefer the moving panel's own exterior node (further from chassis center than the fixed chassis anchor)
        // so the 3D door/hood/trunk trigger sits right on the real panel instead of buried inside the dashboard/footwell!
        std::vector<int> movingNodes;
        for (const auto& br : cp.beamRefs)
        {
            if (br.beamIdx >= 0 && br.beamIdx < ar_num_beams)
            {
                const auto& b = ar_beams[br.beamIdx];
                if (b.p1 && b.p2)
                {
                    const float d1 = b.p1->AbsPosition.squaredDistance(chassisPos);
                    const float d2 = b.p2->AbsPosition.squaredDistance(chassisPos);
                    const node_t* outer = (d2 >= d1) ? b.p2 : b.p1;
                    movingNodes.push_back(outer->pos);
                    handlePos += outer->AbsPosition;
                    cnt++;
                }
            }
        }
        const float cmdProgress = ComputeCommandPairProgress(cp);
        if (cnt <= 0) continue;
        handlePos /= static_cast<float>(cnt);
        // Refine handlePos using the actual panel FlexBody nodes attached to movingNodes (if any non-chassis FlexBody owns them!)
        if (!movingNodes.empty() && !ar_flexbodies.empty())
        {
            int totalNonTyre = 0;
            for (int ni = 0; ni < ar_num_nodes; ++ni)
                if (!ar_nodes[ni].nd_tyre_node && !ar_nodes[ni].nd_rim_node && !ar_nodes[ni].nd_cinecam_node) totalNonTyre++;
            Vector3 fbSum = Vector3::ZERO;
            int fbCnt = 0;
            for (const auto& fb : ar_flexbodies)
            {
                const auto& u = fb.GetUsedNodes();
                if (u.empty() || (totalNonTyre > 20 && static_cast<int>(u.size()) > (totalNonTyre * 35) / 100)) continue;
                bool matched = false;
                for (int mn : movingNodes)
                {
                    if (std::binary_search(u.begin(), u.end(), static_cast<NodeNum_t>(mn))) { matched = true; break; }
                }
                if (matched)
                {
                    for (NodeNum_t nid : u)
                    {
                        if (nid < ar_num_nodes) { fbSum += ar_nodes[nid].AbsPosition; fbCnt++; }
                    }
                }
            }
            if (fbCnt > 0)
                handlePos = fbSum / static_cast<float>(fbCnt);
        }
        // Push slightly outward toward nearest side so handle floats cleanly just outside the door surface!
        Vector3 rel = handlePos - chassisPos;
        const float fwdDot = rel.dotProduct(fwd);
        const float sideDot = rel.dotProduct(right);
        if (std::fabs(sideDot) > 0.25f)
            handlePos += right * ((sideDot > 0.0f ? 1.0f : -1.0f) * 0.14f);

        // Classify which panel kind this authentic commands2 pair owns
        if (lowDesc.find("hood") != std::string::npos || lowDesc.find("bonnet") != std::string::npos)
            cmdCoveredKind[static_cast<int>(LitePartState::PART_HOOD)] = true;
        if (lowDesc.find("trunk") != std::string::npos || lowDesc.find("boot") != std::string::npos ||
            lowDesc.find("tail") != std::string::npos || lowDesc.find("gate") != std::string::npos ||
            lowDesc.find("hatch") != std::string::npos || lowDesc.find("bed") != std::string::npos ||
            lowDesc.find("ramp") != std::string::npos ||
            (lowDesc.find("rear") != std::string::npos && lowDesc.find("door") == std::string::npos))
            cmdCoveredKind[static_cast<int>(LitePartState::PART_TRUNK)] = true;
        if (lowDesc.find("door") != std::string::npos)
        {
            const bool isLeftName = (lowDesc.find("left") != std::string::npos || lowDesc.find("driver") != std::string::npos || lowDesc.find("_l") != std::string::npos || lowDesc.find("fl") != std::string::npos || lowDesc.find("rl") != std::string::npos);
            const bool isRightName = (lowDesc.find("right") != std::string::npos || lowDesc.find("pass") != std::string::npos || lowDesc.find("_r") != std::string::npos || lowDesc.find("fr") != std::string::npos || lowDesc.find("rr") != std::string::npos);
            if (isLeftName && !isRightName)
                cmdCoveredKind[static_cast<int>(LitePartState::PART_DOOR_LEFT)] = true;
            else if (isRightName && !isLeftName)
                cmdCoveredKind[static_cast<int>(LitePartState::PART_DOOR_RIGHT)] = true;
            else if (sideDot < -0.10f)
                cmdCoveredKind[static_cast<int>(LitePartState::PART_DOOR_LEFT)] = true;
            else if (sideDot > 0.10f)
                cmdCoveredKind[static_cast<int>(LitePartState::PART_DOOR_RIGHT)] = true;
            else
            {
                cmdCoveredKind[static_cast<int>(LitePartState::PART_DOOR_LEFT)] = true;
                cmdCoveredKind[static_cast<int>(LitePartState::PART_DOOR_RIGHT)] = true;
            }
        }
        else if (fwdDot > 0.65f && std::fabs(sideDot) < 0.45f)
            cmdCoveredKind[static_cast<int>(LitePartState::PART_HOOD)] = true;
        else if (fwdDot < -0.65f && std::fabs(sideDot) < 0.45f)
            cmdCoveredKind[static_cast<int>(LitePartState::PART_TRUNK)] = true;

        InteractivePartInfo info;
        info.id = "cmd_" + std::to_string(ci);
        info.label = cp.description.empty() ? ("Door " + std::to_string(ci + 1)) : cp.description;
        info.worldPos = handlePos;
        info.isOpen = (cmdProgress > 0.35f);
        if (m_lite.active)
        {
            for (const auto& cd : m_lite.cmdDoors)
            {
                if (cd.cmdPairIdx == static_cast<int>(ci))
                {
                    info.isOpen = cd.isOpen;
                    info.worldPos = chassisPos + R * cd.handleLocal;
                    break;
                }
            }
        }
        info.isCommand = true;
        info.cmdShortKey = cp.shortKey;
        info.cmdLongKey = cp.longKey;
        cmdHandlePositions.push_back(info.worldPos);
        out.push_back(info);
    }

    // 2. Universal Hinged Panels fallback (ONLY for hoods/trunks/doors NOT already driven by real commands2!)
    bool addedKind[7] = {};
    for (size_t i = 0; i < m_lite.parts.size(); ++i)
    {
        const auto& ps = m_lite.parts[i];
        if (ps.detached) continue;
        if ((i < 64) && ((m_hidden_flex_mask & (uint64_t(1) << i)) != 0)) continue;
        const int k = static_cast<int>(ps.kind);
        if (k <= 0 || k >= 7 || addedKind[k] || cmdCoveredKind[k]) continue;

        const Vector3 candPos = chassisPos + R * ps.handleLocal;
        bool overlapsRealCmd = false;
        for (const auto& cpPos : cmdHandlePositions)
        {
            if (cpPos.squaredDistance(candPos) < 0.85f * 0.85f)
            {
                overlapsRealCmd = true;
                break;
            }
        }
        if (overlapsRealCmd) continue;

        InteractivePartInfo info;
        if (ps.kind == LitePartState::PART_HOOD)
        {
            info.id = "panel_hood";
            info.label = "Hood";
            info.isOpen = (m_panel_open_mask & 1u) != 0;
        }
        else if (ps.kind == LitePartState::PART_TRUNK)
        {
            info.id = "panel_trunk";
            info.label = "Trunk";
            info.isOpen = (m_panel_open_mask & 2u) != 0;
        }
        else if (ps.kind == LitePartState::PART_DOOR_LEFT)
        {
            info.id = "panel_door_l";
            info.label = "Left Door";
            info.isOpen = (m_panel_open_mask & 4u) != 0;
        }
        else if (ps.kind == LitePartState::PART_DOOR_RIGHT)
        {
            info.id = "panel_door_r";
            info.label = "Right Door";
            info.isOpen = (m_panel_open_mask & 8u) != 0;
        }
        else
        {
            continue;
        }
        addedKind[k] = true;
        info.worldPos = candPos;
        info.isCommand = false;
        out.push_back(info);
    }
    return out;
}

bool Actor::ToggleInteractivePart(const std::string& partId)
{
    if (partId.rfind("cmd_", 0) == 0)
    {
        const int ci = std::atoi(partId.c_str() + 4);
        if (ci >= 0 && ci < static_cast<int>(ar_command_pairs.size()))
        {
            if (m_lite.active)
            {
                if (!m_lite.partsBuilt && !ar_flexbodies.empty())
                    BuildLitePartTable();
                for (auto& cd : m_lite.cmdDoors)
                {
                    if (cd.cmdPairIdx == ci)
                    {
                        cd.isOpen = !cd.isOpen;
                        cd.openAngVel = cd.isOpen ? 3.2f : -3.8f;
                        if (!cd.isOpen) cd.needsCloseReskin = true;
                        return true;
                    }
                }
            }
            const auto& cp = ar_command_pairs[ci];
            ToggleCommandPair(cp.shortKey, cp.longKey);
            return true;
        }
        return false;
    }

    uint8_t bit = 0;
    LitePartState::Kind targetKind = LitePartState::PART_BODY;
    if (partId == "panel_hood")        { bit = 1u; targetKind = LitePartState::PART_HOOD; }
    else if (partId == "panel_trunk")  { bit = 2u; targetKind = LitePartState::PART_TRUNK; }
    else if (partId == "panel_door_l") { bit = 4u; targetKind = LitePartState::PART_DOOR_LEFT; }
    else if (partId == "panel_door_r") { bit = 8u; targetKind = LitePartState::PART_DOOR_RIGHT; }
    else return false;

    if (!m_lite.partsBuilt && !ar_flexbodies.empty())
        BuildLitePartTable();

    m_panel_open_mask ^= bit;
    const bool nowOpen = (m_panel_open_mask & bit) != 0;
    for (auto& ps : m_lite.parts)
    {
        if (ps.kind == targetKind && !ps.detached)
            ps.openAngVel = nowOpen ? 0.65f : -0.85f;
    }
    return true;
}

void Actor::SetPanelOpenMask(uint8_t mask)
{
    const uint8_t diff = m_panel_open_mask ^ mask;
    m_panel_open_mask = mask;
    if (diff == 0) return;
    if (!m_lite.partsBuilt && !ar_flexbodies.empty())
        BuildLitePartTable();
    for (auto& ps : m_lite.parts)
    {
        if (ps.detached) continue;
        uint8_t bit = 0;
        if (ps.kind == LitePartState::PART_HOOD) bit = 1u;
        else if (ps.kind == LitePartState::PART_TRUNK) bit = 2u;
        else if (ps.kind == LitePartState::PART_DOOR_LEFT) bit = 4u;
        else if (ps.kind == LitePartState::PART_DOOR_RIGHT) bit = 8u;
        if (bit != 0 && (diff & bit) != 0)
            ps.openAngVel = ((mask & bit) != 0) ? 3.0f : -3.5f;
    }
}
