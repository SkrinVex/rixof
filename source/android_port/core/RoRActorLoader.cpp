/*
    This source file is part of Rigs of Rods
    Copyright 2005-2012 Pierre-Michel Ricordel
    Copyright 2007-2012 Thomas Fischer
    Copyright 2013-2024 Petr Ohlidal

    Rigs of Rods is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License version 3, as
    published by the Free Software Foundation.
*/

// Actor: Truck file parsing and structure building (wheels, node masses).
// Split out of RoRActor.cpp; shared declarations live in RoRActor.h.

#include "RoRActor.h"
#include "ApproxMath.h"
#include "Collisions.h"
#include "DynamicCollisions.h"
#include "RoRTruckCompat.h"

#include <map>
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
    const std::string& inertiaModelsText,
    const std::string& sectionConfig)
{
    m_step_dt = PHYSICS_DT;
    if (!m_src_text || *m_src_text != truckContent)
        m_src_text = std::make_shared<const std::string>(truckContent);
    m_src_filename = filename;
    m_src_section_config = sectionConfig;
    m_src_torque_models = torqueModelsText;
    m_src_inertia_models = inertiaModelsText;
    m_mech_probe.reset();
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
    m_collision_serial = NextCollisionSerial();
    InvalidateInterCollisionRates();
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
    ar_disassembled = false;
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
    tc_notoggle = false;
    tc_pulse_state = false;
    tc_timer = 0.0f;
    // Fallback for trucks without TractionControl. An authored ratio of 1.0 is valid even after toggling.
    tc_pulse_time = 1.0f / 1800.0f;
    tc_ratio = 2.5f;
    tc_wheelslip_constant = 0.25f;
    tc_slip_floor = 0.0f;
    ar_mud_tyres = 1.0f;
    m_start_4wd = false;
    std::fill(std::begin(ar_side_slide), std::end(ar_side_slide), 0.0f);
    m_tractioncontrol = false;
    alb_mode = false;
    alb_notoggle = false;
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
    ar_smooth_body = -1.0f;
    ar_windscreen_def = WindscreenDef();
    ar_rear_windscreen_def = WindscreenDef();
    ar_mesh_cuts.clear();
    ar_brake_disc_defs.clear();
    ar_windscreen.reset();
    ar_rear_windscreen.reset();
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
    ar_custom_particles.clear();
    ar_cparticles_active = false;
    m_anim_previous_crank = 0.f;
    m_anim_shift_timer = 0.f;
    m_anim_previous_gear = 0;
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
    ar_cc_has_directive = false;
    ar_cc_min_speed_ms = 0.0f;
    ar_cc_can_brake = false;
    m_cc_brake = 0.0f;
    m_user_brake = 0.0f;
    ar_sl_enabled = false;
    ar_sl_speed_limit_ms = 0.0f;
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
    ar_explicit_headlight_modes = 0;
    ar_headlight_modes_cached = -1;
    ar_light_caps_cached = false;
    ar_explicit_tow_front = -1;
    ar_explicit_tow_rear = -1;
    ar_radio_load_on = false;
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
    ar_part_zones.clear();

    if (!inertiaModelsText.empty())
        m_inertia_cfg.LoadDefaultInertiaModelsFromText(inertiaModelsText);
    if (m_inertia_cfg.IsEmpty())
        m_inertia_cfg.LoadBuiltinDefaults();
    for (int i = 1; i <= MAX_COMMANDS; ++i)
    {
        ar_command_key[i].command_inertia = CmdKeyInertia();
        ar_command_key[i].rotator_inertia = CmdKeyInertia();
    }
    ar_compat.Clear();
    ar_collision_box_nodes.clear();
    ar_collision_bounding_boxes.clear();
    int numCollisionBoxes = 0;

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
        SUBMESH_TEXCOORDS, SUBMESH_CAB, COLLISIONBOXES, CUSTOM_DASH_INPUTS, PARTICLES, IGNORED
    };

    Section section = Section::NONE;
    bool flares3Section = false;
    std::vector<std::pair<size_t, FlareRuntime>> flareInertia; // flares3 inertia, applied after parsing // FLARES2 section opened by 'flares3' (inertia-enabled flares)
    std::vector<std::pair<std::string, int>> customDashInputs; // 'customdashboardinputs' (name, DC_* type)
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
    struct InertiaParams { float start = 0.f, stop = 0.f; std::string startFn, stopFn; };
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
        bool isRot2 = false;
        InertiaParams inertia; // effective (resolved against set_inertia_defaults at parse time)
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
        int cameraMode = -2;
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
        int cameraMode = -2;
    };
    std::vector<DeferredFlexBody> deferredFlexBodies;
    std::vector<DeferredProp> deferredProps;

    bool hasEngine = false;
    float engMinRpm = 1000.f, engMaxRpm = 2200.f, engTorque = 1500.f, engDiff = 3.5f;
    float engRev = 8.0f, engNeut = 0.0f;
    std::vector<float> engGears;
    bool hasEngOption = false;
    // engturbo: version, tinertiaFactor, nturbos, param1 [, param2..param11]; 9999 = "not given" like upstream RigDef::Engturbo
    bool hasEngTurbo = false;
    int etVersion = 1, etNTurbos = 1;
    float etInertia = 1.0f;
    float etParams[11] = {9999, 9999, 9999, 9999, 9999, 9999, 9999, 9999, 9999, 9999, 9999};
    float eoInertia = 10.f, eoClutch = -1.f, eoCtime = 0.2f, eoStime = 0.5f, eoPstime = 0.2f;
    float eoIrpm = 800.f, eoSrpm = 300.f, eoMaxMix = 0.1f, eoMinMix = 0.0f, eoBrake = -1.f;
    char eoType = 't';
    std::vector<std::pair<float, float>> customTorqueCurvePts;
    std::string namedTorqueModel;
    std::vector<NodeNum_t> fixedNodes;

    // ---- Inertia (upstream set_inertia_defaults + ActorSpawner::_ProcessKeyInertia)
    InertiaParams inertiaDefaults;
    auto cleanInertiaFn = [](std::string f) -> std::string {
        StringUtil::trim(f);
        if (f == "/" || f == "-") f.clear();
        return f;
    };
    auto parseInertia = [](const std::vector<std::string>& a, size_t idx) -> InertiaParams {
        InertiaParams p;
        if (a.size() > idx + 0) p.start = ParseFloat(a[idx + 0], 0.f);
        if (a.size() > idx + 1) p.stop = ParseFloat(a[idx + 1], 0.f);
        if (a.size() > idx + 2) p.startFn = a[idx + 2];
        if (a.size() > idx + 3) p.stopFn = a[idx + 3];
        return p;
    };
    // Effective inertia for one definition, resolved at parse time (defaults may change later in the file)
    auto effectiveInertia = [&](const InertiaParams& own) -> InertiaParams {
        if (own.start != 0.f && own.stop != 0.f)
        {
            InertiaParams e = own;
            e.startFn = cleanInertiaFn(own.startFn);
            e.stopFn = cleanInertiaFn(own.stopFn);
            return e;
        }
        if (inertiaDefaults.start > 0.f || inertiaDefaults.stop > 0.f)
            return inertiaDefaults;
        return InertiaParams{};
    };
    auto resolveInertiaFn = [&](const std::string& fn, const char* kw) -> std::string {
        if (fn.empty() || m_inertia_cfg.HasModel(fn)) return fn;
        // Custom .inertia models are not loaded: fall back to the simple linear ramp
        TruckCompatReport::AddUnique(ar_compat.inertiaFunctionsMissing, fn);
        ar_compat.Downgrade(kw, CompatStatus::Partial, "custom inertia function '" + fn + "' unavailable, using 'linear'");
        return "linear";
    };
    auto applyInertia = [&](const InertiaParams& eff, CmdKeyInertia& target, const char* kw) {
        if (eff.start == 0.f && eff.stop == 0.f) return;
        target.SetCmdKeyDelay(m_inertia_cfg, eff.start, eff.stop,
            resolveInertiaFn(eff.startFn, kw), resolveInertiaFn(eff.stopFn, kw));
    };

    // ---- Comment/description blocks + section configs (sectionconfig / section / end_section)
    // Extract the occupants and airbags extensions before parsing the base vehicle.
    const TruckPreprocessResult pre = PreprocessTruckText(ExtractOccupantSection(truckContent, ar_occupants), sectionConfig);
    ar_section_config = pre.activeConfig;
    ar_compat.configs = pre.configs;
    ar_compat.activeConfig = pre.activeConfig;
    ar_compat.requestedConfig = sectionConfig;
    ar_compat.requestedConfigFound = pre.requestedFound;
    ar_compat.excludedSectionLines = pre.excludedLines;
    ar_compat.commentBlocks = pre.commentBlocks;
    std::string currentBlockKw;
    float bikeLean = 0.0f;
    int bikeHead[2] = {-1, -1};
    int openCockpitOverride = -1; // -1 = auto (true if ;rixof_bike), 0 = force closed, 1 = force open

    std::istringstream iss(pre.text);
    std::string rawLine;
    bool firstLine = true;

    while (std::getline(iss, rawLine))
    {
        // Rixof extension, a comment for Rigs of Rods: wheel slip at which traction control steps in. Upstream
        // documents the second TractionControl value for this but always uses 0.25.
        static const std::string TC_SLIP = ";rixof_tc_slip ";
        if (rawLine.compare(0, TC_SLIP.size(), TC_SLIP) == 0)
        {
            tc_wheelslip_constant = Math::Clamp(ParseFloat(rawLine.substr(TC_SLIP.size()), 0.25f), 0.01f, 1.0f);
            tc_slip_floor = 10.0f; // a tight limit in percent alone would strangle the start
            continue;
        }
        // Rixof extension: how well the tread bites in mud, against a road tyre (Actor::CalcMudWheels).
        static const std::string MUD_TYRES = ";rixof_mud_tyres ";
        if (rawLine.compare(0, MUD_TYRES.size(), MUD_TYRES) == 0)
        {
            ar_mud_tyres = Math::Clamp(ParseFloat(rawLine.substr(MUD_TYRES.size()), 1.0f), 0.3f, 3.0f);
            continue;
        }
        // Rixof extension: grip a tyre loses when it is dragged sideways fast. In Rigs of Rods it grows with the speed instead,
        // and a car thrown broadside at 100 km/h trips over its own wheels.
        static const std::string SIDE = ";rixof_side_slide ";
        if (rawLine.compare(0, SIDE.size(), SIDE) == 0)
        {
            std::istringstream v(rawLine.substr(SIDE.size()));
            float from = 0.0f, to = 0.0f, loss = 0.0f;
            if (v >> from >> to >> loss && from > 0.0f && to > from)
            {
                ar_side_slide[0] = from; ar_side_slide[1] = to; ar_side_slide[2] = Math::Clamp(loss, 0.0f, 0.8f);
            }
            continue;
        }
        // Rixof extension: a `transfercase` that allows 2WD starts in 4WD all the same.
        static const std::string START_4WD = ";rixof_start_4wd";
        if (rawLine.compare(0, START_4WD.size(), START_4WD) == 0)
        {
            m_start_4wd = true;
            continue;
        }
        // Rixof extension: the body bends as one sheet (see FlexBody.cpp, "Smooth body"); the number is how much it buckles.
        static const std::string SMOOTH = ";rixof_smooth_body";
        if (rawLine.compare(0, SMOOTH.size(), SMOOTH) == 0)
        {
            ar_smooth_body = Math::Clamp(ParseFloat(rawLine.substr(SMOOTH.size()), 1.0f), 0.0f, 2.0f);
            continue;
        }
        // Rixof extension: front & rear windscreens, wipers and washers (Windscreen.cpp).
        static const std::string GLASS = ";rixof_windscreen ", WIPER = ";rixof_wiper ", WASHER = ";rixof_washer ";
        static const std::string RGLASS = ";rixof_rear_windscreen ", RWIPER = ";rixof_rear_wiper ", RWASHER = ";rixof_rear_washer ";
        if (rawLine.compare(0, GLASS.size(), GLASS) == 0)
        {
            std::string name = rawLine.substr(GLASS.size());
            StringUtil::trim(name);
            if (name.compare(0, 5, "rear ") == 0)
            {
                name = name.substr(5);
                StringUtil::trim(name);
                ar_rear_windscreen_def.mesh = name;
            }
            else
            {
                ar_windscreen_def.mesh = name;
            }
            continue;
        }
        if (rawLine.compare(0, RGLASS.size(), RGLASS) == 0)
        {
            std::string name = rawLine.substr(RGLASS.size());
            StringUtil::trim(name);
            ar_rear_windscreen_def.mesh = name;
            continue;
        }
        static const std::string STALKS = ";rixof_stalks ";
        if (rawLine.compare(0, STALKS.size(), STALKS) == 0)
        {
            const auto args = SplitArgs(rawLine.substr(STALKS.size()));
            if (args.empty()) continue;
            auto& def = ar_windscreen_def;
            def.stalks = args[0] == "both" ? 2 : args[0] == "wipers" ? 1 : 0;
            for (size_t i = 1; i < args.size(); ++i)
            {
                if (args[i] == "rod") def.stalkRods = true;
                else if (args[i] != "flat") def.stalkDepth = Math::Clamp(ParseFloat(args[i], def.stalkDepth), 0.02f, 0.2f);
            }
            continue;
        }
        static const std::string CUT = ";rixof_cut ";
        if (rawLine.compare(0, CUT.size(), CUT) == 0)
        {
            const auto args = SplitArgs(rawLine.substr(CUT.size()));
            if (args.size() < 7) continue;
            MeshCut c;
            c.mesh = args[0];
            const Vector3 p(ParseFloat(args[1], 0.f), ParseFloat(args[2], 0.f), ParseFloat(args[3], 0.f)), q(ParseFloat(args[4], 0.f), ParseFloat(args[5], 0.f), ParseFloat(args[6], 0.f));
            c.lo = Vector3(std::min(p.x, q.x), std::min(p.y, q.y), std::min(p.z, q.z));
            c.hi = Vector3(std::max(p.x, q.x), std::max(p.y, q.y), std::max(p.z, q.z));
            ar_mesh_cuts.push_back(c);
            continue;
        }
        if (rawLine.compare(0, WIPER.size(), WIPER) == 0 || rawLine.compare(0, WASHER.size(), WASHER) == 0
            || rawLine.compare(0, RWIPER.size(), RWIPER) == 0 || rawLine.compare(0, RWASHER.size(), RWASHER) == 0)
        {
            bool isRearWiper = rawLine.compare(0, RWIPER.size(), RWIPER) == 0 || rawLine.compare(0, RWASHER.size(), RWASHER) == 0;
            const bool wiper = rawLine.compare(0, WIPER.size(), WIPER) == 0 || rawLine.compare(0, RWIPER.size(), RWIPER) == 0;
            const size_t pfxLen = rawLine.compare(0, WIPER.size(), WIPER) == 0 ? WIPER.size()
                : rawLine.compare(0, RWIPER.size(), RWIPER) == 0 ? RWIPER.size()
                : rawLine.compare(0, WASHER.size(), WASHER) == 0 ? WASHER.size()
                : RWASHER.size();
            auto args = SplitArgs(rawLine.substr(pfxLen));
            // Also support trailing "rear" tag directly on ;rixof_wiper / ;rixof_washer!
            if (!args.empty() && args.back() == "rear")
            {
                isRearWiper = true;
                args.pop_back();
            }
            const auto num = [&](size_t i, float def) { return i < args.size() ? ParseFloat(args[i], def) : def; };
            if (args.size() < 3) continue;
            WindscreenDef& targetDef = isRearWiper ? ar_rear_windscreen_def : ar_windscreen_def;
            const Vector3 at(num(0, 0.f), num(1, 0.f), num(2, 0.f));
            if (!wiper) { targetDef.nozzles.push_back({ at, args.size() > 3 && args[3] == "hidden" }); continue; }
            WiperDef w;
            w.pivot = at;
            w.arm = Math::Clamp(num(3, 0.4f), 0.05f, 2.f);
            w.blade = Math::Clamp(num(4, 0.5f), 0.05f, 2.f);
            w.park = num(5, 0.f);
            w.sweep = Math::Clamp(num(6, 90.f), -180.f, 180.f);
            w.style = args.size() > 7 && args[7] == "flat" ? 1 : 0;
            w.tilt = Math::Clamp(num(8, 0.f), -90.f, 90.f);
            targetDef.wipers.push_back(w);
            continue;
        }
        // Rixof extension: a two-wheeler that leans into turns, see RoRActorBike.cpp.
        static const std::string BIKE = ";rixof_bike";
        if (rawLine.compare(0, BIKE.size(), BIKE) == 0)
        {
            std::istringstream args(rawLine.substr(BIKE.size()));
            std::string lean;
            args >> lean >> bikeHead[0] >> bikeHead[1];
            if (!args) bikeHead[0] = bikeHead[1] = -1;
            bikeLean = ParseFloat(lean, 45.0f);
            continue;
        }
        // Rixof extension: open-air cockpit (unmuffled audio, no side-window lean, symmetric head look).
        // Enabled automatically for ;rixof_bike; can also be set on any ATV, buggy, kart, convertible, boat or bike mod.
        //   ;rixof_open_cockpit [1|0|on|off|true|false]
        static const std::string OPEN_COCKPIT = ";rixof_open_cockpit";
        if (rawLine.size() >= OPEN_COCKPIT.size() &&
            std::equal(OPEN_COCKPIT.begin(), OPEN_COCKPIT.end(), rawLine.begin(),
                       [](char a, char b) { return a == static_cast<char>(std::tolower(static_cast<unsigned char>(b))); }) &&
            (rawLine.size() == OPEN_COCKPIT.size() || std::isspace(static_cast<unsigned char>(rawLine[OPEN_COCKPIT.size()]))))
        {
            std::istringstream args(rawLine.substr(OPEN_COCKPIT.size()));
            std::string flag;
            args >> flag;
            for (auto& ch : flag) ch = static_cast<char>(std::tolower(static_cast<unsigned char>(ch)));
            if (flag == "0" || flag == "false" || flag == "off" || flag == "no")
                openCockpitOverride = 0;
            else
                openCockpitOverride = 1;
            continue;
        }
        // Rixof extension: explicit glowing brake discs/drums on any wheel, motorcycle, or mod.
        //   ;rixof_brakes <all|front|rear|wheel_idx> <disc|drum|none> [radius_m] [offset_0_1] [caliper|nocaliper] [thickness_m]
        static const std::string BRAKES_EXT = ";rixof_brakes ";
        if (rawLine.compare(0, BRAKES_EXT.size(), BRAKES_EXT) == 0)
        {
            const auto args = SplitArgs(rawLine.substr(BRAKES_EXT.size()));
            if (args.size() >= 2)
            {
                BrakeDiscDef bd;
                std::string tgt = args[0];
                std::transform(tgt.begin(), tgt.end(), tgt.begin(), [](unsigned char c) { return static_cast<char>(std::tolower(c)); });
                if (tgt == "all") bd.target = -1;
                else if (tgt == "front") bd.target = -2;
                else if (tgt == "rear") bd.target = -3;
                else bd.target = std::max(0, static_cast<int>(std::lround(ParseFloat(tgt, 0.f))));

                std::string knd = args[1];
                std::transform(knd.begin(), knd.end(), knd.begin(), [](unsigned char c) { return static_cast<char>(std::tolower(c)); });
                if (knd == "none" || knd == "off") bd.kind = 0;
                else if (knd == "drum") bd.kind = 2;
                else bd.kind = 1;

                int numPos = 0;
                for (size_t i = 2; i < args.size(); ++i)
                {
                    std::string tok = args[i];
                    std::transform(tok.begin(), tok.end(), tok.begin(), [](unsigned char c) { return static_cast<char>(std::tolower(c)); });
                    if (tok == "caliper") { bd.caliper = 1; continue; }
                    if (tok == "nocaliper" || tok == "nocalliper" || tok == "no_caliper") { bd.caliper = 0; continue; }
                    const float val = ParseFloat(tok, -1.f);
                    if (val < 0.f) continue;
                    if (numPos == 0) bd.radius = Math::Clamp(val, 0.0f, 0.45f);
                    else if (numPos == 1) bd.offset = Math::Clamp(val, 0.02f, 0.98f);
                    else if (numPos == 2) bd.thickness = Math::Clamp(val, 0.006f, 0.16f);
                    ++numPos;
                }
                ar_brake_disc_defs.push_back(bd);
            }
            continue;
        }
        // Rixof extension: explicit headlight mode count (1 = single ON/OFF, 2 = low+high).
        //   ;rixof_headlight_modes <1|2>
        static const std::string HL_MODES = ";rixof_headlight_modes ";
        if (rawLine.compare(0, HL_MODES.size(), HL_MODES) == 0)
        {
            const int m = static_cast<int>(std::lround(ParseFloat(rawLine.substr(HL_MODES.size()), 0.f)));
            if (m == 1 || m == 2) ar_explicit_headlight_modes = m;
            continue;
        }
        // Rixof extension: explicit front & rear tow rope attachment node indices.
        //   ;rixof_tow_points <front_node> <rear_node>
        static const std::string TOW_PTS = ";rixof_tow_points ";
        if (rawLine.compare(0, TOW_PTS.size(), TOW_PTS) == 0)
        {
            std::istringstream args(rawLine.substr(TOW_PTS.size()));
            int fNode = -1, rNode = -1;
            if (args >> fNode) ar_explicit_tow_front = fNode;
            if (args >> rNode) ar_explicit_tow_rear = rNode;
            continue;
        }
        // Rixof extension: which body part a mesh belongs to, when its name does not say so.
        //   ;rixof_zone door_left: some_panel.mesh, some_trim*
        static const std::string ZONE = ";rixof_zone ";
        if (rawLine.compare(0, ZONE.size(), ZONE) == 0)
        {
            AddPartZone(rawLine.substr(ZONE.size()));
            continue;
        }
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

        // Compatibility report: every keyword line is recorded; block keywords own the following data lines
        const TruckKeywordInfo* kwInfo = FindTruckKeyword(firstTok);
        if (kwInfo)
        {
            ar_compat.CountKeyword(kwInfo->name);
            if (kwInfo->kind == TruckKwKind::Block)
                currentBlockKw = kwInfo->name;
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

        if (firstTok == "set_inertia_defaults")
        {
            // Upstream RigDef::Parser::ParseDirectiveSetInertiaDefaults
            auto args = SplitRoRTokens(line.substr(firstTok.size()));
            if (!args.empty())
            {
                const float startDelay = ParseFloat(args[0], 0.f);
                const float stopDelay = (args.size() > 1) ? ParseFloat(args[1], 0.f) : 0.f;
                if (startDelay < 0.f || stopDelay < 0.f)
                {
                    inertiaDefaults = InertiaParams{};
                }
                else
                {
                    inertiaDefaults.start = startDelay;
                    inertiaDefaults.stop = stopDelay;
                    if (args.size() > 2) inertiaDefaults.startFn = args[2];
                    if (args.size() > 3) inertiaDefaults.stopFn = args[3];
                }
            }
            continue;
        }
        if (firstTok == "default_skin")
        {
            std::string skin = line.substr(firstTok.size());
            StringUtil::trim(skin);
            std::replace(skin.begin(), skin.end(), '_', ' ');
            ar_compat.defaultSkin = skin;
            continue;
        }
        if (firstTok == "flexbody_camera_mode" || firstTok == "prop_camera_mode")
        {
            auto args = SplitRoRTokens(line.substr(firstTok.size()));
            const int mode = args.empty() ? -2 : ParseInt(args[0], -2);
            if (firstTok == "flexbody_camera_mode" && !deferredFlexBodies.empty())
                deferredFlexBodies.back().cameraMode = mode;
            if (firstTok == "prop_camera_mode" && !deferredProps.empty())
                deferredProps.back().cameraMode = mode;
            continue;
        }
        if (firstTok == "collisionboxes") { section = Section::COLLISIONBOXES; continue; }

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
            // Upstream RigDef::Parser::ParseDirectiveAddAnimation: comma-separated
            // "ratio, lower, upper, source: a|b, mode: x-rotation|y-offset, event: NAME, autoanimate..."
            if (section == Section::PROPS && !deferredProps.empty())
            {
                std::vector<std::string> toks;
                {
                    std::stringstream ss(line.substr(firstTok.size()));
                    std::string item;
                    while (std::getline(ss, item, ',')) { StringUtil::trim(item); toks.push_back(item); }
                }
                if (toks.size() >= 4)
                {
                    PropAnimDef base;
                    base.factor = ParseFloat(toks[0], 0.0f);
                    base.lowerLimit = ParseFloat(toks[1], 0.0f);
                    base.upperLimit = ParseFloat(toks[2], 0.0f);
                    std::vector<std::string> sources, modes;
                    auto splitPipe = [](const std::string& v) {
                        std::vector<std::string> out;
                        std::stringstream vs(v);
                        std::string it;
                        while (std::getline(vs, it, '|')) { StringUtil::trim(it); if (!it.empty()) out.push_back(it); }
                        return out;
                    };
                    for (size_t ai = 3; ai < toks.size(); ++ai)
                    {
                        const std::string& tk = toks[ai];
                        const size_t colon = tk.find(':');
                        std::string key = (colon == std::string::npos) ? tk : tk.substr(0, colon);
                        std::string val = (colon == std::string::npos) ? "" : tk.substr(colon + 1);
                        StringUtil::trim(key);
                        StringUtil::trim(val);
                        StringUtil::toLowerCase(key);
                        if (colon == std::string::npos)
                        {
                            if (key == "autoanimate" || key == "noflip" || key == "bounce" || key == "eventlock")
                                TruckCompatReport::AddUnique(ar_compat.propAnimModesMissing, key);
                            continue;
                        }
                        if (key == "source")
                        {
                            std::string lv = val;
                            StringUtil::toLowerCase(lv);
                            for (auto& v : splitPipe(lv)) sources.push_back(v);
                        }
                        else if (key == "mode")
                        {
                            std::string lv = val;
                            StringUtil::toLowerCase(lv);
                            for (auto& v : splitPipe(lv)) modes.push_back(v);
                        }
                        else if (key == "event")
                        {
                            base.eventName = val;
                            for (char& ch : base.eventName) ch = static_cast<char>(std::toupper(static_cast<unsigned char>(ch)));
                        }
                        else if (key == "link")
                        {
                            TruckCompatReport::AddUnique(ar_compat.propAnimSourcesMissing, "link:" + val);
                        }
                    }
                    // Pick the first source the runtime can evaluate; record the rest.
                    for (const auto& src : sources)
                    {
                        TruckCompatReport::AddUnique(ar_compat.propAnimSourcesUsed, src);
                        const bool ok = IsPropAnimSourceSupported(src);
                        if (ok && base.source.empty()) base.source = src;
                        else if (!ok) TruckCompatReport::AddUnique(ar_compat.propAnimSourcesMissing, src);
                    }
                    if (base.source.empty() && !sources.empty()) base.source = sources.front();
                    if (base.source == "event")
                    {
                        if (base.eventName.rfind("COMMANDS_", 0) == 0)
                        {
                            const int key = ParseInt(base.eventName.substr(9), -1);
                            if (key >= 1 && key <= MAX_COMMANDS) base.eventCmdKey = key;
                        }
                        if (base.eventCmdKey < 0)
                            TruckCompatReport::AddUnique(ar_compat.propAnimSourcesMissing,
                                "event:" + (base.eventName.empty() ? std::string("?") : base.eventName));
                    }
                    for (const auto& m : modes)
                    {
                        if (m != "x-rotation" && m != "y-rotation" && m != "z-rotation" &&
                            m != "x-offset" && m != "y-offset" && m != "z-offset")
                            continue;
                        PropAnimDef anim = base;
                        anim.mode = m;
                        if (!anim.source.empty())
                            deferredProps.back().anims.push_back(anim);
                    }
                }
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
                    if (low.find("notoggle") != std::string::npos) alb_notoggle = true;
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
                    if (low.find("notoggle") != std::string::npos) tc_notoggle = true;
                }
            }
            continue;
        }
        if (firstTok == "fusedrag") { section = Section::FUSEDRAG; continue; }
        if (firstTok == "flares") { section = Section::FLARES; continue; }
        if (firstTok == "materialflarebindings") { section = Section::FLARE_BINDINGS; continue; }
        if (firstTok == "flares2" || firstTok == "flares3") { section = Section::FLARES2; flares3Section = (firstTok == "flares3"); continue; }
        if (firstTok == "customdashboardinputs") { section = Section::CUSTOM_DASH_INPUTS; continue; }
        if (firstTok == "particles") { section = Section::PARTICLES; continue; }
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

        // 'cruisecontrol <min speed m/s>, <autobrake 0/1>' (upstream Parser::ParseCruiseControl: both required)
        if (firstTok == "cruisecontrol")
        {
            auto a = SplitRoRTokens(line);
            if (a.size() >= 3)
            {
                ar_cc_has_directive = true;
                ar_cc_min_speed_ms = ParseFloat(a[1], 0.0f);
                ar_cc_can_brake = ParseFloat(a[2], 0.0f) != 0.0f;
            }
            continue;
        }
        // 'speedlimiter <max speed m/s>' (upstream Parser::ParseSpeedLimiter; compared with wheel speed in m/s)
        if (firstTok == "speedlimiter")
        {
            auto a = SplitRoRTokens(line);
            if (a.size() >= 2)
            {
                const float v = ParseFloat(a[1], 0.0f);
                if (v > 0.0f)
                {
                    ar_sl_enabled = true;
                    ar_sl_speed_limit_ms = v;
                }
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

        // Every remaining truck keyword is consumed here so its data lines never leak into the
        // previous block: block keywords open an ignored block, directives are single-line.
        // (Status/notes for these come from the keyword table in RoRTruckCompat.cpp.)
        if (kwInfo && firstTok != "transfercase" && firstTok != "interaxles")
        {
            if (kwInfo->kind == TruckKwKind::Block)
                section = Section::IGNORED;
            continue;
        }
        if (!kwInfo && firstTok == "disable_camera_reset")
            continue;

        // Data line: account it to the open block (or as orphan when no block is open)
        if (section == Section::NONE)
            ar_compat.orphanLines++;
        else if (!currentBlockKw.empty())
            ar_compat.CountEntry(currentBlockKw);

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
        case Section::ENGTURBO:
        {
            // upstream Parser::ParseEngturbo: at least 4 values; the last valid line wins (ProcessEngturbo per line)
            auto args = SplitRoRTokens(line);
            if (args.size() >= 4)
            {
                hasEngTurbo = true;
                etVersion = static_cast<int>(ParseFloat(args[0], 1.0f));
                etInertia = ParseFloat(args[1], 1.0f);
                etNTurbos = std::min(static_cast<int>(ParseFloat(args[2], 1.0f)), 4);
                for (int pi = 0; pi < 11; ++pi)
                    etParams[pi] = (static_cast<size_t>(3 + pi) < args.size() && !args[3 + pi].empty()) ? ParseFloat(args[3 + pi], 9999.0f) : 9999.0f;
            }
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
                    // Upstream RigDef::Parser::ParseHook: tokens are separated by whitespace, ',', ':' and '|';
                    // value options take the next token ("hookgroup: -840" == "hookgroup -840").
                    const auto toks = SplitArgs(line, ", \t:|");
                    for (size_t ai = 1; ai < toks.size(); ++ai)
                    {
                        std::string low = toks[ai];
                        StringUtil::trim(low);
                        StringUtil::toLowerCase(low);
                        // tolerate "key=value" written as one token
                        std::string inlineVal;
                        const size_t eq = low.find('=');
                        if (eq != std::string::npos)
                        {
                            inlineVal = low.substr(eq + 1);
                            low = low.substr(0, eq);
                        }
                        const bool hasValue = !inlineVal.empty() || (ai + 1 < toks.size());
                        auto takeValue = [&]() -> std::string {
                            if (!inlineVal.empty()) return inlineVal;
                            return toks[++ai];
                        };
                        if (hasValue && low == "hookrange") hd.lockRange = ParseFloat(takeValue(), hd.lockRange);
                        else if (hasValue && low == "speedcoef") hd.speedCoef = ParseFloat(takeValue(), hd.speedCoef);
                        else if (hasValue && low == "maxforce") hd.maxForce = ParseFloat(takeValue(), hd.maxForce);
                        else if (hasValue && low == "timer") hd.timerPreset = ParseFloat(takeValue(), hd.timerPreset);
                        else if (hasValue && (low == "hookgroup" || low == "hgroup")) hd.hookGroup = ParseInt(takeValue(), hd.hookGroup);
                        else if (hasValue && (low == "lockgroup" || low == "lgroup")) hd.lockGroup = ParseInt(takeValue(), hd.lockGroup);
                        else if (hasValue && (low == "shortlimit" || low == "short_limit")) hd.minLength = ParseFloat(takeValue(), hd.minLength);
                        else if (low == "selflock" || low == "self-lock" || low == "self_lock") hd.selfLock = true;
                        else if (low == "autolock" || low == "auto-lock" || low == "auto_lock") hd.autoLock = true;
                        else if (low == "nodisable" || low == "no-disable" || low == "no_disable") hd.noDisable = true;
                        else if (low == "norope" || low == "no-rope" || low == "no_rope") hd.noRope = true;
                        else if (low == "visible" || low == "vis") hd.visible = true;
                        else if (low == "invisible") hd.visible = false;
                    }
                    // Upstream ActorSpawner::ProcessHook: auto-lock hooks left in the default group move to group -2
                    if (hd.autoLock && hd.hookGroup == -1)
                        hd.hookGroup = -2;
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
                    // Upstream ParseHydros: optional inertia at args 4..7; ActorSpawner::_ProcessKeyInertia
                    applyInertia(effectiveInertia(parseInertia(args, 4)), hb.hb_inertia, "hydros");
                    ar_hydros.push_back(hb);
                }
            }
            break;
        }
        case Section::COMMANDS:
        case Section::COMMANDS2:
        {
            const bool isCmd2 = (section == Section::COMMANDS2);
            const size_t minArgs = isCmd2 ? 8 : 7;
            // Upstream RigDef::Parser::TokenizeCurrentLine: commas and whitespace both separate tokens, so
            // "ip lock_container 0.0, 0.0, smoothcrane revprogressiv 0 1" is options, description, 4 inertia
            // fields, affect_engine, needs_engine (also covers missing commas, e.g. Terex-RT-130 line 1716).
            // Explicit empty ",," slots are kept (empty options field before a description).
            std::vector<std::string> args = SplitRoRTokens(line);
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
                        const size_t fieldShift = 0;
                        if (args.size() > off + 4) opts = args[off + 4];
                        if (args.size() > off + 5 && !args[off + 5].empty())
                        {
                            const std::string& dfield = args[off + 5];
                            const char c0 = dfield[0];
                            // upstream takes this token as the description unconditionally; a bare number is not shown
                            if (!((c0 >= '0' && c0 <= '9') || c0 == '-' || c0 == '.'))
                                desc = dfield;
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
                            // Upstream RigDef::Command2 defaults: affect_engine = 1, needs_engine = true; both
                            // 'commands' and 'commands2' parse them after the inertia fields
                            // (RigDef_Parser.cpp ParseCommandsUnified, ActorSpawner.cpp:3765-3769).
                            float engCoupling = 1.0f;
                            bool needsEng = true;
                            const size_t inertiaIdx = off + 6 - fieldShift;
                            const InertiaParams cmdInertia = effectiveInertia(parseInertia(args, inertiaIdx));
                            if (validShort) applyInertia(cmdInertia, ar_command_key[keyShort].command_inertia, isCmd2 ? "commands2" : "commands");
                            if (validLong) applyInertia(cmdInertia, ar_command_key[keyLong].command_inertia, isCmd2 ? "commands2" : "commands");
                            if (args.size() > inertiaIdx + 4 && !args[inertiaIdx + 4].empty())
                                engCoupling = ParseFloat(args[inertiaIdx + 4], 1.0f);
                            if (args.size() > inertiaIdx + 5 && !args[inertiaIdx + 5].empty())
                            {
                                // Ogre::StringConverter::parseBool: true/yes/1 -> true, anything else -> false
                                std::string nb = args[inertiaIdx + 5];
                                StringUtil::toLowerCase(nb);
                                needsEng = (nb.rfind("true", 0) == 0 || nb.rfind("yes", 0) == 0 || nb.rfind("1", 0) == 0);
                            }

                            commandbeam_t cbShort;
                            cbShort.cmb_beam_index = static_cast<uint16_t>(bi);
                            cbShort.cmb_speed = std::fabs(rateShort);
                            cbShort.cmb_boundary_length = shortLim;
                            cbShort.cmb_center_length = 1.0f;
                            cbShort.cmb_engine_coupling = engCoupling;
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
                                    if (existing->rawDescription.empty() && !desc.empty())
                                        existing->rawDescription = desc;
                                    if (is1p || is1pc)
                                        existing->is1Press = true;
                                }
                                else
                                {
                                    CommandPairInfo cp;
                                    cp.shortKey = keyShort;
                                    cp.longKey = keyLong;
                                    cp.description = desc;
                                    cp.rawDescription = desc;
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
            auto args = SplitRoRTokens(line); // upstream tokenizer parity (comma + whitespace separators)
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
                dr.isRot2 = isRot2;
                dr.inertia = effectiveInertia(parseInertia(args, 13 + off));
                if (args.size() > 17 + off && !args[17 + off].empty())
                    dr.engineCoupling = ParseFloat(args[17 + off], 1.0f);
                if (args.size() > 18 + off && !args[18 + off].empty())
                {
                    std::string nb = args[18 + off];
                    StringUtil::toLowerCase(nb);
                    dr.needsEngine = (nb.rfind("true", 0) == 0 || nb.rfind("yes", 0) == 0 || nb.rfind("1", 0) == 0);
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
                    {
                        // Upstream: the 'control number' column is the custom light number for 'u' and the
                        // dashboard input name for 'd'; it is ignored for every other type.
                        std::string cn = args[ti + 1];
                        StringUtil::trim(cn);
                        if (fd.type == 'd') fd.dashLinkName = cn;
                        else fd.controlNumber = ParseInt(cn, -1);
                    }
                    if (args.size() > ti + 2 && !args[ti + 2].empty())
                        fd.blinkDelayMs = ParseInt(args[ti + 2], -2);
                    // Legacy parking-brake indicator: 'u' flare with control number 12 (upstream special case)
                    if (fd.type == 'u' && fd.controlNumber == 12)
                    {
                        fd.type = 'd';
                        fd.dashLinkName = "parkingbrake";
                    }
                    fd.isFlares3 = isF2 && flares3Section;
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
                    if (fd.isFlares3)
                    {
                        // upstream Parser::ParseFlares3 snapshots set_inertia_defaults at this point
                        FlareRuntime rt;
                        const InertiaParams& in = inertiaDefaults;
                        if (in.start > 0.f || in.stop > 0.f)
                        {
                            rt.inertia.SetSimpleDelay(m_inertia_cfg, in.start, in.stop,
                                resolveInertiaFn(cleanInertiaFn(in.startFn), "flares3"),
                                resolveInertiaFn(cleanInertiaFn(in.stopFn), "flares3"));
                        }
                        rt.usesInertia = true;
                        flareInertia.emplace_back(ar_flares.size() - 1, rt);
                    }
                }
            }
            break;
        }
        case Section::PARTICLES:
        {
            // upstream Parser::ParseParticles: emitter node, reference node, particle system template name
            auto args = SplitCommaOrSpaceKeepEmpty(line);
            if (args.size() >= 3)
            {
                NodeNum_t e = resolveNode(args[0]);
                NodeNum_t r = resolveNode(args[1]);
                std::string name = args[2];
                StringUtil::trim(name);
                if (e != NODENUM_INVALID && r != NODENUM_INVALID && !name.empty())
                    ar_custom_particles.push_back({e, r, name});
            }
            break;
        }
        case Section::CUSTOM_DASH_INPUTS:
        {
            auto args = SplitCommaOrSpaceKeepEmpty(line);
            if (args.size() >= 2)
            {
                std::string name = args[0], type = args[1];
                StringUtil::trim(name);
                StringUtil::trim(type);
                int dc = DC_INVALID;
                if (type == "bool") dc = DC_BOOL;
                else if (type == "int") dc = DC_INT;
                else if (type == "float") dc = DC_FLOAT;
                else if (type == "string") dc = DC_CHAR;
                if (dc != DC_INVALID && !name.empty()) customDashInputs.emplace_back(name, dc);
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
                        td.maxStress = std::max(0.0f, ParseFloat(args[6], 100000.0f)); // upstream: no clamp
                    if (args.size() >= 8 && !args[7].empty())
                        td.group = ParseInt(args[7], -1);
                    td.beamSpring = beamDef.spring * beamDef.scale_spring;
                    td.beamDamp = beamDef.damp * beamDef.scale_damp;
                    td.beamBreak = beamDef.breaking * beamDef.scale_break;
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
                        tr.hookUnlock = (opts.find('h') != std::string::npos);
                        tr.hookLock = (opts.find('H') != std::string::npos);
                        tr.hookToggle = tr.hookLock || tr.hookUnlock;
                        tr.blocker = (opts.find('B') != std::string::npos || opts.find('b') != std::string::npos);
                        tr.autoLock = (opts.find('A') != std::string::npos);
                        // Upstream ActorSpawner::ProcessTrigger OPTION_c_COMMAND_STYLE: limits are given as length ratios
                        // like command beams -> convert to shock-style delta fractions.
                        if (opts.find('c') != std::string::npos)
                        {
                            tr.contractionLimit = std::fabs(tr.contractionLimit - 1.0f);
                            tr.expansionLimit = tr.expansionLimit - 1.0f;
                        }
                    }
                    ar_triggers.push_back(tr);
                }
            }
            break;
        }
        case Section::ANIMATORS:
        {
            // Upstream RigDef::Parser::ParseAnimator + ActorSpawner::ProcessAnimator:
            // "n1, n2, lengthening factor, opt1 | opt2 | shortlimit:x | longlimit:y"
            // An animator is a hydro beam driven by vehicle state (Actor::CalcAnimators). Upstream reads the
            // options from the 4th field only; extra comma fields are accepted here too (lenient superset).
            std::vector<std::string> args;
            {
                std::stringstream ss(line);
                std::string item;
                while (std::getline(ss, item, ',')) { StringUtil::trim(item); args.push_back(item); }
            }
            if (args.size() >= 4)
            {
                NodeNum_t n1 = resolveNode(args[0]);
                NodeNum_t n2 = resolveNode(args[1]);
                if (n1 != NODENUM_INVALID && n2 != NODENUM_INVALID && n1 != n2)
                {
                    AnimatorDef ad;
                    ad.nodeA = n1;
                    ad.nodeB = n2;
                    ad.rate = ParseFloat(args[2], 0.0f);
                    bool invisible = false;
                    bool hasShort = false, hasLong = false;
                    float shortLimit = 0.f, longLimit = 0.f;
                    BitMask_t animFlags = 0;
                    float animParam = 0.f;
                    std::vector<std::string> opts;
                    for (size_t ai = 3; ai < args.size(); ++ai)
                    {
                        std::stringstream os(args[ai]);
                        std::string o;
                        while (std::getline(os, o, '|')) { StringUtil::trim(o); if (!o.empty()) opts.push_back(o); }
                    }
                    for (const auto& tok : opts)
                    {
                        // Numbered aero keywords (throttle1, rpm2, aerotorq1, aeropit1, aerostatus1): air vehicles
                        // only; parsed so they don't count as unknown, inert on land vehicles (no aeroengines).
                        {
                            size_t d = 0;
                            while (d < tok.size() && !std::isdigit(static_cast<unsigned char>(tok[d]))) ++d;
                            const std::string kw = tok.substr(0, d);
                            if (d < tok.size() && d > 0 &&
                                (kw == "throttle" || kw == "rpm" || kw == "aerotorq" || kw == "aeropit" || kw == "aerostatus"))
                            {
                                animParam = static_cast<float>(std::max(0, ParseInt(tok.substr(d), 1) - 1));
                                if (kw == "throttle") animFlags |= ANIM_FLAG_THROTTLE;
                                else if (kw == "rpm") animFlags |= ANIM_FLAG_RPM;
                                else if (kw == "aerotorq") animFlags |= ANIM_FLAG_AETORQUE;
                                else if (kw == "aeropit") animFlags |= ANIM_FLAG_AEPITCH;
                                else animFlags |= ANIM_FLAG_AESTATUS;
                                continue;
                            }
                        }
                        if (tok.compare(0, 10, "shortlimit") == 0 || tok.compare(0, 9, "longlimit") == 0)
                        {
                            const size_t c = tok.find(':');
                            if (c != std::string::npos)
                            {
                                const float v = static_cast<float>(std::strtod(tok.c_str() + c + 1, nullptr));
                                if (tok[0] == 's') { shortLimit = v; hasShort = true; }
                                else { longLimit = v; hasLong = true; }
                            }
                            continue;
                        }
                        if (tok == "vis") { invisible = false; continue; }
                        if (tok == "inv") { invisible = true; continue; }
                        struct Opt { const char* name; BitMask_t flag; float param; };
                        static const Opt kOpts[] = {
                            {"airspeed", ANIM_FLAG_AIRSPEED, -1.f}, {"vvi", ANIM_FLAG_VVI, -1.f},
                            {"altimeter100k", ANIM_FLAG_ALTIMETER, 1.f}, {"altimeter10k", ANIM_FLAG_ALTIMETER, 2.f},
                            {"altimeter1k", ANIM_FLAG_ALTIMETER, 3.f}, {"aoa", ANIM_FLAG_AOA, -1.f},
                            {"flap", ANIM_FLAG_FLAP, -1.f}, {"airbrake", ANIM_FLAG_AIRBRAKE, -1.f},
                            {"roll", ANIM_FLAG_ROLL, -1.f}, {"pitch", ANIM_FLAG_PITCH, -1.f},
                            {"brakes", ANIM_FLAG_BRAKE, -1.f}, {"accel", ANIM_FLAG_ACCEL, -1.f},
                            {"clutch", ANIM_FLAG_CLUTCH, -1.f}, {"speedo", ANIM_FLAG_SPEEDO, -1.f},
                            {"tacho", ANIM_FLAG_TACHO, -1.f}, {"turbo", ANIM_FLAG_TURBO, -1.f},
                            {"parking", ANIM_FLAG_PBRAKE, -1.f}, {"shifterman1", ANIM_FLAG_SHIFTER, 1.f},
                            {"shifterman2", ANIM_FLAG_SHIFTER, 2.f}, {"sequential", ANIM_FLAG_SHIFTER, 3.f},
                            {"shifterlin", ANIM_FLAG_SHIFTER, 4.f}, {"torque", ANIM_FLAG_TORQUE, -1.f},
                            {"rudderboat", ANIM_FLAG_BRUDDER, -1.f}, {"throttleboat", ANIM_FLAG_BTHROTTLE, -1.f},
                            // upstream parses 'difflock' but never maps it to an animation flag (no effect)
                            {"difflock", 0, -1.f},
                        };
                        bool known = false;
                        for (const auto& o : kOpts)
                        {
                            if (tok != o.name) continue;
                            animFlags |= o.flag;
                            if (o.param >= 0.f) animParam = o.param;
                            known = true;
                            break;
                        }
                        if (!known)
                        {
                            std::string low = tok;
                            StringUtil::toLowerCase(low);
                            TruckCompatReport::AddUnique(ar_compat.animatorOptionsMissing, low);
                        }
                    }
                    int bi = addBeam(n1, n2, beamDef, currentDetacherGroup);
                    if (bi >= 0 && bi < static_cast<int>(ar_beams_storage.size()))
                    {
                        beam_t& b = ar_beams_storage[bi];
                        // upstream: "set the limits to something with sense by default"
                        b.shortbound = hasShort ? shortLimit : 0.99999f;
                        b.longbound = hasLong ? longLimit : 1000000.0f;
                        b.bm_type = BEAM_HYDRO;
                        ar_beams_invisible[bi] = invisible;

                        hydrobeam_t hb;
                        hb.hb_beam_index = static_cast<uint16_t>(bi);
                        hb.hb_speed = ad.rate;
                        hb.hb_ref_length = b.L;
                        hb.hb_flags = 0;
                        hb.hb_anim_flags = animFlags;
                        hb.hb_anim_param = animParam;
                        if (inertiaDefaults.start > 0.f && inertiaDefaults.stop > 0.f)
                            applyInertia(inertiaDefaults, hb.hb_inertia, "animators");
                        ar_hydros.push_back(hb);

                        ad.beamIndex = bi;
                        ad.refLength = b.L;
                        ad.animFlags = animFlags;
                        ad.animParam = animParam;
                        ad.shortLimit = b.shortbound;
                        ad.longLimit = b.longbound;
                        ar_animators.push_back(std::move(ad));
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
        case Section::COLLISIONBOXES:
        {
            // Upstream RigDef::Parser::ParseCollisionBox + ActorSpawner::ProcessCollisionBox
            const int16_t boxId = static_cast<int16_t>(numCollisionBoxes++);
            for (const auto& tok : SplitRoRTokens(line))
            {
                NodeNum_t n = resolveNode(tok);
                if (n != NODENUM_INVALID)
                    ar_nodes_storage[n].nd_coll_bbox_id = boxId; // later boxes re-assign (upstream)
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
        fb.cameraMode = dfb.cameraMode;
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
        pd.cameraMode = dp.cameraMode;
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
            applyInertia(dr.inertia, ar_command_key[dr.keyLeft].rotator_inertia, dr.isRot2 ? "rotators2" : "rotators");
        if (dr.keyRight >= 1 && dr.keyRight <= MAX_COMMANDS)
            applyInertia(dr.inertia, ar_command_key[dr.keyRight].rotator_inertia, dr.isRot2 ? "rotators2" : "rotators");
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
            cp.rawDescription = dr.description;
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
        if (hasEngTurbo) // upstream order: engine, engoption, engturbo
            ar_engine->SetTurboOptions(etVersion, etInertia, etNTurbos, etParams[0], etParams[1], etParams[2], etParams[3], etParams[4],
                                       etParams[5], etParams[6], etParams[7], etParams[8], etParams[9], etParams[10]);
        ar_engine->startEngine();
    }
    else
    {
        // Trailers spawn with parking brakes engaged until coupled to a truck
        ar_parking_brake = true;
    }

    // Dashboard inputs: upstream registers 'customdashboardinputs' before any flare is processed,
    // so 'd' flares may reference custom inputs regardless of section order in the file.
    ar_dashboard.Reset();
    for (const auto& [name, dc] : customDashInputs)
        ar_dashboard.RegisterCustomInput(name, dc);
    for (auto& fl : ar_flares)
    {
        if (fl.type != 'd') continue;
        fl.dashLink = ar_dashboard.GetLinkIDForName(fl.dashLinkName);
        if (fl.dashLink >= 0 && ar_dashboard.GetDataType(fl.dashLink) != DC_BOOL)
            fl.dashLink = -1; // upstream reads _getBool(): only bool inputs can light a flare
    }
    InitFlareRuntime();
    for (auto& [idx, rt] : flareInertia)
    {
        if (idx >= ar_flare_rt.size()) continue;
        ar_flare_rt[idx].usesInertia = rt.usesInertia;
        ar_flare_rt[idx].inertia = rt.inertia;
    }
    m_odometer_total = 0.0;
    m_odometer_user = 0.0;
    ar_dash_locked = false;
    ar_dash_ties_mode = 0;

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
    const int authoredLinks = m_num_axle_diffs;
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
        m_transfer_case->tr_4wd_mode = !m_transfer_case->tr_2wd || (m_start_4wd && hasCoupling);
        ApplyTransferDrive();
        // Without a second axle the box only changes the gear ratio: the axles that `interaxles` links to the first one are
        // driven as well. A lorry with twin rear wheels needs this, its left and right pair are two "axles".
        for (int pass = 0; !hasCoupling && pass < authoredLinks; ++pass)
            for (int i = 0; i < authoredLinks; ++i)
            {
                const auto& a = *m_wheel_diffs[m_axle_diffs[i]->di_idx_1];
                const auto& b = *m_wheel_diffs[m_axle_diffs[i]->di_idx_2];
                const bool drivenA = ar_wheels[a.di_idx_1].wh_propulsed != WheelPropulsion::NONE;
                const bool drivenB = ar_wheels[b.di_idx_1].wh_propulsed != WheelPropulsion::NONE;
                if (drivenA == drivenB) continue;
                for (int w : {drivenA ? b.di_idx_1 : a.di_idx_1, drivenA ? b.di_idx_2 : a.di_idx_2})
                {
                    ar_wheels[w].wh_propulsed = WheelPropulsion::FORWARD;
                    m_proped_wheel_pairs[m_num_proped_wheels++] = w;
                }
            }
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
        if (!hasEngine && ar_num_wheels > 0)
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

    // Cache rest-pose longest edge of every cab triangle so torn/stretched triangles after disassembly
    // or explosion never form invisible walls for walkers, inter/intra collisions, posts, or snowmen.
    for (int ci = 0; ci < ar_num_cabs; ++ci)
    {
        const int i0 = ar_cabs[ci * 3 + 0];
        const int i1 = ar_cabs[ci * 3 + 1];
        const int i2 = ar_cabs[ci * 3 + 2];
        if (i0 >= 0 && i1 >= 0 && i2 >= 0 && i0 < ar_num_nodes && i1 < ar_num_nodes && i2 < ar_num_nodes)
        {
            const Vector3& a = ar_nodes[i0].AbsPosition;
            const Vector3& b = ar_nodes[i1].AbsPosition;
            const Vector3& c = ar_nodes[i2].AbsPosition;
            ar_cab_rest_max_edge[ci] = std::max(a.distance(b), std::max(b.distance(c), c.distance(a)));
        }
        else
        {
            ar_cab_rest_max_edge[ci] = 0.0f;
        }
    }

    // Precompute a fixed set of stable permanent chassis nodes for CalculateAveragePosition() & ar_orbit_nodes:
    // Exclude wheels (rim/tyre/hub axis), cinecams, and detachable panels/doors/bumpers/hoods (reachable only
    // via detacher_group != 0 beams) so a detached door/wheel/panel left behind after a crash NEVER drags the
    // vehicle center or seated driver out of the cabin!
    ar_chassis_center_nodes.clear();
    if (ar_main_camera_node_pos >= 0 && ar_main_camera_node_pos < ar_num_nodes)
    {
        std::vector<uint8_t> wheelNode(static_cast<size_t>(ar_num_nodes), 0);
        for (int wi = 0; wi < ar_num_wheels; ++wi)
        {
            const wheel_t& w = ar_wheels[wi];
            if (w.wh_axis_node_0 && w.wh_axis_node_0->pos < ar_num_nodes) wheelNode[w.wh_axis_node_0->pos] = 1;
            if (w.wh_axis_node_1 && w.wh_axis_node_1->pos < ar_num_nodes) wheelNode[w.wh_axis_node_1->pos] = 1;
            for (int k = 0; k < w.wh_num_nodes; ++k)
                if (w.wh_nodes[k] && w.wh_nodes[k]->pos < ar_num_nodes) wheelNode[w.wh_nodes[k]->pos] = 1;
        }
        // BFS from main camera anchor over permanent (detacher_group == 0) non-virtual structural beams.
        std::vector<std::vector<int>> permAdj(static_cast<size_t>(ar_num_nodes));
        for (int bi = 0; bi < ar_num_beams; ++bi)
        {
            const beam_t& b = ar_beams[bi];
            if (b.bm_broken || b.bm_disabled || b.bm_type == BEAM_VIRTUAL || b.detacher_group != 0) continue;
            if (!b.p1 || !b.p2) continue;
            const int i1 = b.p1->pos, i2 = b.p2->pos;
            if (i1 < 0 || i2 < 0 || i1 >= ar_num_nodes || i2 >= ar_num_nodes) continue;
            if (wheelNode[i1] || wheelNode[i2]) continue;
            permAdj[i1].push_back(i2);
            permAdj[i2].push_back(i1);
        }
        std::vector<uint8_t> coreChassis(static_cast<size_t>(ar_num_nodes), 0);
        std::vector<int> bfsQ;
        bfsQ.reserve(static_cast<size_t>(ar_num_nodes));
        auto seedCore = [&](int seed) {
            if (seed >= 0 && seed < ar_num_nodes && !wheelNode[seed] && !coreChassis[seed]) {
                coreChassis[seed] = 1;
                bfsQ.push_back(seed);
            }
        };
        seedCore(ar_main_camera_node_pos);
        seedCore(ar_main_camera_node_dir);
        seedCore(ar_main_camera_node_roll);
        for (size_t qi = 0; qi < bfsQ.size(); ++qi)
        {
            for (int nb : permAdj[bfsQ[qi]])
            {
                if (!coreChassis[nb]) { coreChassis[nb] = 1; bfsQ.push_back(nb); }
            }
        }
        int coreEligible = 0;
        for (int n = 0; n < ar_num_nodes; ++n)
        {
            if (coreChassis[n] && !ar_nodes[n].nd_no_ground_contact && !ar_nodes[n].nd_tyre_node && !ar_nodes[n].nd_rim_node && !ar_nodes[n].nd_cinecam_node && !wheelNode[n])
                ++coreEligible;
        }
        const bool useCoreFilter = (coreEligible >= 4);

        const Vector3 camRef = ar_nodes[ar_main_camera_node_pos].AbsPosition;
        float maxSpanSq = 0.0f;
        for (int n = 0; n < ar_num_nodes; ++n)
        {
            if (ar_nodes[n].nd_no_ground_contact || ar_nodes[n].nd_tyre_node || ar_nodes[n].nd_rim_node || ar_nodes[n].nd_cinecam_node || wheelNode[n]) continue;
            if (useCoreFilter && !coreChassis[n]) continue;
            float d2 = ar_nodes[n].AbsPosition.squaredDistance(camRef);
            if (d2 > maxSpanSq) maxSpanSq = d2;
        }
        const float radius = std::max(4.5f, std::sqrt(maxSpanSq) * 0.55f);
        const float radiusSq = radius * radius;
        for (int n = 0; n < ar_num_nodes; ++n)
        {
            if (ar_nodes[n].nd_no_ground_contact || ar_nodes[n].nd_tyre_node || ar_nodes[n].nd_rim_node || ar_nodes[n].nd_cinecam_node || wheelNode[n]) continue;
            if (useCoreFilter && !coreChassis[n]) continue;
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
    ShareUnderside();
    CleanDirt();
    ar_dirt_axis = spawnRot.Inverse() * GetDirection();
    ar_dirt_axis.y = 0.0f;
    if (ar_dirt_axis.normalise() < 0.1f) ar_dirt_axis = Vector3(1, 0, 0);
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
    if (!HasIceEngine())
        ar_engine_temp_c = ar_ambient_temp_c;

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
    ValidateOccupantNodes(ar_occupants, ar_num_nodes);
    FinalizeTruckMetadata(numCollisionBoxes);
    if (bikeLean > 0.0f) SetupBike(bikeLean, bikeHead[0], bikeHead[1]);
    ar_open_cockpit = (openCockpitOverride >= 0) ? (openCockpitOverride != 0) : m_bike.on;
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

// The lowest body node of every 0.45 m column stands for a piece of the underside: that is what lies on mud and drags
// through it (Collisions::mudContact), whatever the number and the mass of the nodes a mod is built of.
void Actor::ShareUnderside()
{
    constexpr float COLUMN = 0.45f;
    std::map<std::pair<int, int>, int> lowest;
    for (int i = 0; i < ar_num_nodes; i++)
    {
        node_t& n = ar_nodes[i];
        n.nd_belly = 0.f;
        if (n.nd_tyre_node || n.nd_rim_node || n.nd_cinecam_node || n.nd_no_ground_contact) continue;
        const Vector3& p = ar_initial_node_positions[i];
        const std::pair<int, int> at(static_cast<int>(std::floor(p.x / COLUMN)), static_cast<int>(std::floor(p.z / COLUMN)));
        const auto known = lowest.emplace(at, i);
        if (!known.second && p.y < ar_initial_node_positions[known.first->second].y) known.first->second = i;
    }
    if (lowest.empty()) return;
    // Outline: every row is filled from its first to its last column.
    float area = 0.f;
    for (auto it = lowest.begin(); it != lowest.end();)
    {
        const int row = it->first.first, from = it->first.second;
        int to = from;
        for (; it != lowest.end() && it->first.first == row; ++it) to = it->first.second;
        area += (to - from + 1) * COLUMN * COLUMN;
    }
    for (const auto& column : lowest) ar_nodes[column.second].nd_belly = area / lowest.size();
}
