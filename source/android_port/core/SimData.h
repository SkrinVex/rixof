/*
    This source file is part of Rigs of Rods
    Copyright 2005-2012 Pierre-Michel Ricordel
    Copyright 2007-2012 Thomas Fischer
    Copyright 2013-2023 Petr Ohlidal

    Rigs of Rods is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License version 3, as
    published by the Free Software Foundation.
*/

#pragma once

#include "OgreMathCompat.h"
#include "SimConstants.h"
#include "CmdKeyInertia.h"

#include <array>
#include <cstdint>
#include <cstring>
#include <memory>
#include <string>
#include <unordered_map>
#include <vector>

namespace RoR {

class Actor;
struct ground_model_t;
struct shock_t;

struct node_t
{
    static const int8_t INVALID_BBOX = -1;

    node_t() { reset(); }
    node_t(size_t _pos) { reset(); pos = static_cast<NodeNum_t>(_pos); }

    void reset()
    {
        RelPosition = Ogre::Vector3::ZERO;
        AbsPosition = Ogre::Vector3::ZERO;
        Velocity = Ogre::Vector3::ZERO;
        Forces = Ogre::Vector3::ZERO;
        mass = 0.0f;
        inv_mass = 1.0f;
        buoyancy = 0.0f;
        friction_coef = NODE_FRICTION_COEF_DEFAULT;
        surface_coef = NODE_SURFACE_COEF_DEFAULT;
        volume_coef = NODE_VOLUME_COEF_DEFAULT;
        pos = NODENUM_INVALID;
        nd_coll_bbox_id = INVALID_BBOX;
        nd_lockgroup = -1;

        nd_cab_node = false;
        nd_rim_node = false;
        nd_tyre_node = false;
        nd_contacter = false;
        nd_contactable = false;
        nd_has_ground_contact = false;
        nd_has_mesh_contact = false;
        nd_immovable = false;
        nd_loaded_mass = false;
        nd_no_ground_contact = false;
        nd_override_mass = false;
        nd_under_water = false;
        nd_no_mouse_grab = false;
        nd_cinecam_node = false;
        nd_damaged = false;

        nd_tread_load = nd_lateral_speed = 0.f;
        nd_avg_collision_slip = 0.0f;
        nd_last_collision_slip = Ogre::Vector3::ZERO;
        nd_last_collision_force = Ogre::Vector3::ZERO;
        nd_last_collision_gm = nullptr;
        nd_scrape = 0.0f;
        nd_scrape_dir_x = 1.0f;
        nd_scrape_dir_y = 0.0f;
        nd_lockgroup = -1;
    }

    // Hot 64-byte cache line (accessed every 2000 Hz substep in CalcBeams & CalcNodes)
    Ogre::Vector3   RelPosition;
    Ogre::Vector3   Velocity;
    Ogre::Vector3   Forces;
    Ogre::Vector3   AbsPosition;
    Ogre::Real      mass;
    Ogre::Real      inv_mass;
    Ogre::Real      friction_coef;
    NodeNum_t       pos;
    int16_t         nd_coll_bbox_id;
    int16_t         nd_lockgroup;

    bool            nd_cab_node:1;
    bool            nd_rim_node:1;
    bool            nd_tyre_node:1;
    bool            nd_contacter:1;
    bool            nd_contactable:1;
    bool            nd_has_ground_contact:1;
    bool            nd_has_mesh_contact:1;
    bool            nd_immovable:1;
    bool            nd_loaded_mass:1;
    bool            nd_no_ground_contact:1;
    bool            nd_override_mass:1;
    bool            nd_under_water:1;
    bool            nd_in_lava:1;
    bool            nd_no_mouse_grab:1;
    bool            nd_cinecam_node:1;
    bool            nd_damaged:1;

    // Cold fields (water, buoyancy, slip/audio/effects telemetry)
    Ogre::Real      buoyancy;
    Ogre::Real      surface_coef;
    Ogre::Real      volume_coef;
    float           nd_tread_load; // pressure x nominal tread area per node (N)
    float           nd_lateral_speed; // absolute hub speed along the axle (m/s)
    float           nd_axle_grip = 1.0f;
    float           nd_hub_speed = 0.f; // speed of the wheel over the ground (m/s)
    float           nd_side_keep = 1.0f; // what is left of the grip when the wheel slides fast sideways (see Actor::ar_side_slide)
    bool            nd_ror_tyre = false; // friction exactly as in Rigs of Rods (see Actor::ar_ror_tyres)
    uint8_t         nd_tyre_kind = 0; // TyreKind of the tyre this node belongs to (0 = standard)
    Ogre::Real      nd_avg_collision_slip;
    Ogre::Vector3   nd_last_collision_slip;
    Ogre::Vector3   nd_last_collision_force;
    int32_t         nd_wall = -1;     // the side of a wall, fence or post of the map this node has gone in through (Collisions::nodeCollision)
    uint8_t         nd_let_out = 0;   // physics steps for which walls let this node of a wheel through, see Collisions::freeWheel
    uint8_t         nd_vice = 0;      // physics steps for which the wall it presses on is slippery, see Collisions::loosen
    ground_model_t* nd_last_collision_gm;
    Ogre::Real      nd_scrape;       // Accumulated surface abrasion/scratch intensity [0..1]
    Ogre::Real      nd_scrape_dir_x; // Dominant scrape streak direction in chassis local space
    Ogre::Real      nd_scrape_dir_y;
    float           nd_belly = 0.f;  // share of the vehicle's underside this node stands for (m2, 0 = not on the underside)
    float           nd_mud_bed = -1e9f; // height at which the mud under it starts to carry (it gives way for good)
};

struct beam_t
{
    // Hot 64-byte cache line (99.5% of beams touch ONLY this cache line in CalcBeams!)
    node_t*         p1 = nullptr;
    node_t*         p2 = nullptr;
    float           k = 0.f;
    float           d = 0.f;
    float           L = 0.f;
    float           minmaxposnegstress = 0.f;
    float           stress = 0.f;
    SpecialBeam     bounded = SpecialBeam::NOSHOCK;
    BeamType        bm_type = BeamType::BEAM_NORMAL;
    bool            bm_disabled = false;
    bool            bm_inter_actor = false;
    bool            bm_broken = false;
    float           refL = 0.f;
    float           shortbound = 0.f;
    float           longbound = 0.f;
    float           strength = 0.f;
    float           plastic_coef = 0.f;

    // Cold fields (plastic deformation, breaking, shocks, detachers, debug)
    float           maxposstress = 0.f;
    float           maxnegstress = 0.f;
    int             detacher_group = DEFAULT_DETACHER_GROUP;
    Actor*          bm_locked_actor = nullptr;
    shock_t*        shock = nullptr;

    float           initial_beam_strength = 0.f;
    float           default_beam_deform = 0.f;
    float           default_beam_diameter = 0.f;

    bool            bm_disassembled = false;
    float           debug_k = 0.f;
    float           debug_d = 0.f;
    float           debug_v = 0.f;
};

struct shock_t
{
    int   beamid = 0;
    int   flags = 0;
    bool  trigger_enabled = true;
    float trigger_switch_state = 0.f;
    float trigger_boundary_t = 0.f;
    int   trigger_cmdlong = 0;
    int   trigger_cmdshort = 0;
    bool  trigger_infringing = false;
    int   last_debug_state = 0;

    float springin = 0.f;
    float dampin = 0.f;
    float sprogin = 0.f;
    float dprogin = 0.f;
    float springout = 0.f;
    float dampout = 0.f;
    float sprogout = 0.f;
    float dprogout = 0.f;

    float splitin = 0.f;
    float dslowin = 0.f;
    float dfastin = 0.f;
    float splitout = 0.f;
    float dslowout = 0.f;
    float dfastout = 0.f;

    float sbd_spring = DEFAULT_SPRING;
    float sbd_damp = DEFAULT_DAMP;
    float sbd_break = BEAM_BREAK;

    float shock_precompression = 1.f;
};

struct collcab_rate_t
{
    int rate = 0;
    int distance = 0;
};

struct wheel_t
{
    int         wh_num_nodes = 0;
    node_t*     wh_nodes[50] = {};
    int         wh_num_rim_nodes = 0;
    node_t*     wh_rim_nodes[50] = {};
    WheelBraking wh_braking = WheelBraking::NONE;
    node_t*     wh_arm_node = nullptr;
    node_t*     wh_near_attach_node = nullptr;
    node_t*     wh_axis_node_0 = nullptr;
    node_t*     wh_axis_node_1 = nullptr;
    WheelPropulsion wh_propulsed = WheelPropulsion::NONE;
    Ogre::Real  wh_radius = 0.f;
    Ogre::Real  wh_rim_radius = 0.f;
    Ogre::Real  wh_speed = 0.f;
    Ogre::Real  wh_avg_speed = 0.f;
    Ogre::Real  wh_alb_coef = 1.f;
    Ogre::Real  wh_tc_coef = 1.f;
    Ogre::Real  wh_mass = 0.f;
    Ogre::Real  wh_torque = 0.f;
    Ogre::Real  wh_last_torque = 0.f;
    Ogre::Real  wh_last_retorque = 0.f;
    float       wh_net_rp = 0.f;
    float       wh_width = 0.f;
    float       wh_phys_width = 0.f;
    float       wh_brake_scale = 1.0f;
    float       wh_brake_temp_c = 22.0f;     // Brake rotor/pad temperature (°C)
    float       wh_brake_steam = 0.0f;       // 0..1 water/puddle/snow quench steam intensity
    float       wh_brake_power_acc = 0.0f;   // Accumulated brake friction energy (J) since last thermal step
    float       wh_disc_warp = 0.0f;         // 0..1 irreversible thermal/quench rotor warp (shudder + drag + visual wobble)
    bool        wh_disc_cracked = false;     // true = shattered/cracked brake rotor (near-zero wheel braking)
    uint8_t     wh_brake_circuit = 0;        // 0 = Circuit A (FL+RR / front), 1 = Circuit B (FR+RL / rear)
    float       wh_tyre_temp_c = 28.0f;      // Tyre tread/carcass temperature (°C)
    float       wh_tyre_wear = 0.0f;         // 0..1 cumulative thermal carcass wear (1.0 -> blowout)
    float       wh_tyre_slip_acc = 0.0f;     // Accumulated tyre friction slip work (J) since last thermal step
    float       wh_prev_crush = 0.0f;        // Previous frame sidewall crush ratio (for true shock-rate pinch detection)
    float       wh_base_axle_grip = -1.0f;   // Cached base nd_axle_grip before thermal scaling (<0 = uncaptured)
    bool        wh_is_detached = false;
    int         wh_base_node_idx = -1;
    float       wh_mud = 0.f;           // how deep it stands in mud (m), and how fast its tread slips there (m/s)
    float       wh_mud_slip = 0.f;
    float       wh_mud_bed = -1e9f;     // height at which the mud under it starts to carry (it gives way for good)
    float       wh_mud_dug = 0.f;       // mud thrown out from under it and not yet taken off the field (m)
    bool        wh_rim_reverse = false;
    std::string wh_rim_mesh;
    std::string wh_band_material;

    float debug_rpm = 0.f;
    float debug_torque = 0.f;
    Ogre::Vector3 debug_vel = Ogre::Vector3::ZERO;
    Ogre::Vector3 debug_slip = Ogre::Vector3::ZERO;
    Ogre::Vector3 debug_force = Ogre::Vector3::ZERO;
    Ogre::Vector3 debug_scaled_cforce = Ogre::Vector3::ZERO;
};

struct wheeldetacher_t
{
    int wd_wheel_id = 0;
    int wd_detacher_group = 0;
};

struct commandbeam_state_t
{
    commandbeam_state_t() { std::memset(this, 0, sizeof(commandbeam_state_t)); }
    int8_t auto_moving_mode;
    bool   pressed_center_mode:1;
    bool   auto_move_lock:1;
    bool   has_rest_err:1;
    float  swing_vel;       // Free-swinging momentum (m/s along actuator) for open doors/panels
    float  snag_accum;      // Accumulated obstacle-snag/pry impulse -> rips open door cleanly off hinges!
    float  rest_time;       // Seconds since the actuators of this panel stopped (its own rebound is not a push)
    float  rest_err_smooth; // Settled static preload baseline so stiff RoR hinges never false-close when parked
};

struct commandbeam_t
{
    uint16_t cmb_beam_index = 0;
    float    cmb_engine_coupling = 1.f;
    float    cmb_center_length = 1.f;
    float    cmb_speed = 0.f;
    float    cmb_boundary_length = 1.f;

    bool     cmb_is_contraction:1;
    bool     cmb_is_force_restricted:1;
    bool     cmb_needs_engine:1;
    bool     cmb_is_autocentering:1;
    bool     cmb_plays_sound:1;
    bool     cmb_is_1press:1;
    bool     cmb_is_1press_center:1;

    std::shared_ptr<commandbeam_state_t> cmb_state;
};

struct command_t
{
    int commandValueState = 0;
    float commandValue = 0;
    float triggerInputValue = 0.f;
    float playerInputValue = 0.f;
    bool trigger_cmdkeyblock_state = false;
    std::vector<commandbeam_t> beams;
    std::vector<int> rotators;
    Ogre::String description;
    CmdKeyInertia rotator_inertia;
    CmdKeyInertia command_inertia;
};

struct hydrobeam_t
{
    uint16_t  hb_beam_index{0};
    float     hb_ref_length{0};
    float     hb_speed{0};
    BitMask_t hb_flags{0};
    BitMask_t hb_anim_flags{0};
    float     hb_anim_param{0};
    CmdKeyInertia hb_inertia;
};

struct rotator_t
{
    bool needs_engine = false;
    NodeNum_t nodes1[4] = {};
    NodeNum_t nodes2[4] = {};
    NodeNum_t axis1 = 0;
    NodeNum_t axis2 = 0;
    float angle = 0.f;
    float rate = 0.f;
    float force = 0.f;
    float tolerance = 0.f;
    float engine_coupling = 0.f;
    float debug_rate = 0.f;
    float debug_aerror = 0.f;
};

class CmdKeyArray
{
public:
    command_t& operator[](int index)
    {
        if (index >= 0 && index <= MAX_COMMANDS)
        {
            return m_commandkey[index];
        }
        else if (index < 0)
        {
            return m_virtualkey[index];
        }
        else
        {
            return m_dummykey;
        }
    }
    const command_t& operator[](int index) const
    {
        if (index >= 0 && index <= MAX_COMMANDS)
            return m_commandkey[index];
        auto it = m_virtualkey.find(index);
        if (it != m_virtualkey.end())
            return it->second;
        return m_dummykey;
    }
private:
    std::array<command_t, MAX_COMMANDS + 1> m_commandkey;
    std::unordered_map<int, command_t> m_virtualkey;
    command_t m_dummykey;
};

struct ground_model_t;

struct collision_box_t
{
    bool virt = false;
    bool refined = false;
    bool selfrotated = false;
    bool camforced = false;
    bool enabled = true;
    CollisionEventFilter event_filter = EVENT_ALL;
    short eventsourcenum = -1;
    Ogre::Vector3 lo = Ogre::Vector3::ZERO;
    Ogre::Vector3 hi = Ogre::Vector3::ZERO;
    Ogre::Vector3 center = Ogre::Vector3::ZERO;
    Ogre::Quaternion rot = Ogre::Quaternion::IDENTITY;
    Ogre::Quaternion unrot = Ogre::Quaternion::IDENTITY;
    Ogre::Vector3 selfcenter = Ogre::Vector3::ZERO;
    Ogre::Quaternion selfrot = Ogre::Quaternion::IDENTITY;
    Ogre::Quaternion selfunrot = Ogre::Quaternion::IDENTITY;
    Ogre::Vector3 relo = Ogre::Vector3::ZERO;
    Ogre::Vector3 rehi = Ogre::Vector3::ZERO;
    Ogre::Vector3 campos = Ogre::Vector3::ZERO;
    Ogre::Vector3 debug_verts[8] = {};
    ground_model_t* gm = nullptr;
    std::string reverb_preset_name;
};
typedef std::vector<collision_box_t*> CollisionBoxPtrVec;

/// Post, trunk, pillar or rail: a collision box or a piece of a mesh so thin that a car's nodes can straddle it.
struct static_post_t
{
    Ogre::Vector3 center = Ogre::Vector3::ZERO;
    Ogre::Vector3 axis = Ogre::Vector3::UNIT_Y; //!< Unit vector along the post
    float halfLength = 0.0f;
    float radius = 0.0f;
    ground_model_t* gm = nullptr;
};

struct ground_model_t
{
    float va = 3.0f;
    float ms = 1.2f;
    float mc = 0.75f;
    float t2 = 0.01f;
    float vs = 6.0f;
    float alpha = 2.0f;
    float strength = 1.0f;

    float fluid_density = 0.0f;
    float flow_consistency_index = 0.0f;
    float flow_behavior_index = 1.0f;
    float solid_ground_level = 0.0f;
    float drag_anisotropy = 0.0f;

    int fx_type = 0;
    Ogre::ColourValue fx_colour;
    char name[256] = {};

    char basename[256] = {};
    char particle_name[256] = {};
    uint8_t winter_class = 0;   // 0 other, 1 loose snow, 2 packed snow, 3 ice (tyre compounds)
    float wet_grip = 1.0f;      // what is left of the grip once it is soaked (Collisions::weatherGrip)
    bool holds_water = false;   // hard and even: puddles in summer, patches of ice in winter
    bool is_lava = false;       // molten lava / magma volume: sinks, burns tyres, ignites & cooks off vehicle

    int fx_particle_amount = 20;
    float fx_particle_min_velo = 5.0f;
    float fx_particle_max_velo = 99999.0f;
    float fx_particle_fade = -1.0f;
    float fx_particle_timedelta = 1.0f;
    float fx_particle_velo_factor = 0.7f;
    float fx_particle_ttl = 2.0f;
};

/// Tyre compounds (vehicle configurator): grip multiplier of tyre nodes per surface class.
enum TyreKind : uint8_t { TYRE_STANDARD = 0, TYRE_WINTER = 1, TYRE_STUDDED = 2 };
inline float TyreSurfaceGrip(uint8_t kind, uint8_t winterClass)
{
    //                                other  snow   packed  ice
    static const float k[3][4] = { { 1.00f, 1.00f, 1.00f, 1.00f },    // standard (summer / all-round)
                                   { 0.95f, 1.25f, 1.28f, 1.35f },    // winter (soft compound, sipes)
                                   { 0.92f, 1.25f, 1.38f, 2.30f } };  // studded
    return k[kind < 3 ? kind : 0][winterClass < 4 ? winterClass : 0];
}

struct SubmeshCabTri
{
    NodeNum_t nodes[3] = {NODENUM_INVALID, NODENUM_INVALID, NODENUM_INVALID};
    float u[3] = {0.f, 0.f, 0.f};
    float v[3] = {0.f, 0.f, 0.f};
    float rest_max_edge = 0.f;
    bool has_texcoords = false;
    bool backmesh = false;
    bool contact = false;
};

} // namespace RoR
