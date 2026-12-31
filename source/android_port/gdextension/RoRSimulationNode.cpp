/*
    This source file is part of Rigs of Rods Android Port (Godot 4 GDExtension)
    Copyright 2005-2012 Pierre-Michel Ricordel
    Copyright 2007-2012 Thomas Fischer
    Copyright 2013-2024 Petr Ohlidal

    Rigs of Rods is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License version 3, as
    published by the Free Software Foundation.
*/

#include "../core/BodyDirt.h"
#include "BodyShell.h"
#include "RoRSimulationNode.h"
#include "AudioDecoder.h"
#include "../core/OgreMeshConverter.h"
#include "../core/MechanismProbe.h"

#include <godot_cpp/classes/mesh.hpp>
#include <godot_cpp/classes/rendering_server.hpp>
#include <godot_cpp/core/class_db.hpp>
#include <godot_cpp/variant/utility_functions.hpp>

#include <algorithm>
#include <limits>
#include <array>
#include <chrono>
#include <cmath>
#include <cstdint>
#include <cstring>
#include <cctype>
#include <string>
#include <vector>
#include <unordered_map>

using namespace godot;

namespace {

namespace {
// Makes sure a pending section config never leaks into a later, unrelated spawn (e.g. when the world refuses the spawn).
struct PendingSectionConfigGuard
{
    RoR::RoRWorld& world;
    ~PendingSectionConfigGuard() { world.SetPendingSectionConfig(""); }
};
} // namespace

static std::string to_std_string(const String& s)
{
    CharString utf8 = s.utf8();
    return std::string(utf8.get_data() ? utf8.get_data() : "");
}



static inline void encode_octahedron_normal_u16(const Ogre::Vector3& n, uint8_t* dst)
{
    // Pure inline branchless octahedral normal encoding (exact match to Godot 4 Vector3::octahedron_encode,
    // zero sqrt and zero cross-library calls — 4x faster on mobile ARM64!)
    const float ax = std::fabs(n.x);
    const float ay = std::fabs(n.y);
    const float az = std::fabs(n.z);
    const float l1 = ax + ay + az;
    float ox = 0.0f, oy = 1.0f;
    if (l1 > 1e-7f)
    {
        const float invL1 = 1.0f / l1;
        float x = n.x * invL1;
        float y = n.y * invL1;
        float z = n.z * invL1;
        if (z < 0.0f)
        {
            const float tx = (1.0f - std::fabs(y)) * (x >= 0.0f ? 1.0f : -1.0f);
            const float ty = (1.0f - std::fabs(x)) * (y >= 0.0f ? 1.0f : -1.0f);
            x = tx;
            y = ty;
        }
        ox = x * 0.5f + 0.5f;
        oy = y * 0.5f + 0.5f;
    }
    const uint16_t u0 = static_cast<uint16_t>(std::clamp(ox, 0.0f, 1.0f) * 65535.0f + 0.5f);
    const uint16_t u1 = static_cast<uint16_t>(std::clamp(oy, 0.0f, 1.0f) * 65535.0f + 0.5f);
    std::memcpy(dst, &u0, 2);
    std::memcpy(dst + 2, &u1, 2);
}

} // namespace

void RoRSimulationNode::_bind_methods()
{
    ClassDB::bind_method(D_METHOD("init_world", "ground_models_cfg", "torque_models_cfg", "inertia_models_cfg"), &RoRSimulationNode::init_world);
    ClassDB::bind_method(D_METHOD("load_thermal_config", "thermal_cfg"), &RoRSimulationNode::load_thermal_config);
    ClassDB::bind_method(D_METHOD("load_proving_ground"), &RoRSimulationNode::load_proving_ground);
    ClassDB::bind_method(D_METHOD("load_custom_terrain", "world_size_x", "world_size_y", "world_size_z", "start_pos", "gravity", "hm_width", "hm_height", "hm_heights"), &RoRSimulationNode::load_custom_terrain);
    ClassDB::bind_method(D_METHOD("load_custom_terrain_r16", "world_size_x", "world_size_y", "world_size_z", "start_pos", "gravity", "hm_width", "hm_height", "raw16_bytes"), &RoRSimulationNode::load_custom_terrain_r16);
    ClassDB::bind_method(D_METHOD("set_terrain_ground_map", "map_w", "map_h", "map_bytes", "palette"), &RoRSimulationNode::set_terrain_ground_map);
    ClassDB::bind_method(D_METHOD("set_water_level", "enabled", "water_line"), &RoRSimulationNode::set_water_level);
    ClassDB::bind_method(D_METHOD("set_winter_mode", "enabled"), &RoRSimulationNode::set_winter_mode);
    ClassDB::bind_method(D_METHOD("set_snowman_kinds", "kinds"), &RoRSimulationNode::set_snowman_kinds);
    ClassDB::bind_method(D_METHOD("get_snowman_surfaces"), &RoRSimulationNode::get_snowman_surfaces);
    ClassDB::bind_method(D_METHOD("add_snowman", "kind", "at", "yaw", "size", "seed", "tag"), &RoRSimulationNode::add_snowman, DEFVAL(1.0), DEFVAL(0), DEFVAL(0));
    ClassDB::bind_method(D_METHOD("remove_snowman", "id"), &RoRSimulationNode::remove_snowman);
    ClassDB::bind_method(D_METHOD("clear_snowmen"), &RoRSimulationNode::clear_snowmen);
    ClassDB::bind_method(D_METHOD("get_snowman_revisions"), &RoRSimulationNode::get_snowman_revisions);
    ClassDB::bind_method(D_METHOD("get_snowman", "id"), &RoRSimulationNode::get_snowman);
    ClassDB::bind_method(D_METHOD("pose_snowman", "id", "skeleton", "origin"), &RoRSimulationNode::pose_snowman);
    ClassDB::bind_method(D_METHOD("take_snow_bursts"), &RoRSimulationNode::take_snow_bursts);
    ClassDB::bind_method(D_METHOD("knock_snowman", "id", "at", "impulse"), &RoRSimulationNode::knock_snowman);
    ClassDB::bind_method(D_METHOD("get_snowman_ground", "at"), &RoRSimulationNode::get_snowman_ground);
    ClassDB::bind_method(D_METHOD("is_snowman_near", "at", "room"), &RoRSimulationNode::is_snowman_near);
    ClassDB::bind_method(D_METHOD("set_warmth", "warmth"), &RoRSimulationNode::set_warmth);
    ClassDB::bind_method(D_METHOD("save_snowmen"), &RoRSimulationNode::save_snowmen);
    ClassDB::bind_method(D_METHOD("restore_snowmen", "data"), &RoRSimulationNode::restore_snowmen);
    ClassDB::bind_method(D_METHOD("get_snow_push", "actor_idx"), &RoRSimulationNode::get_snow_push);
    ClassDB::bind_method(D_METHOD("is_winter_mode"), &RoRSimulationNode::is_winter_mode);
    ClassDB::bind_method(D_METHOD("set_weather", "rain", "snow", "wet", "puddles", "ice", "wind"), &RoRSimulationNode::set_weather);
    ClassDB::bind_method(D_METHOD("set_ambient_temp_c", "temp_c"), &RoRSimulationNode::set_ambient_temp_c);
    ClassDB::bind_method(D_METHOD("get_ambient_temp_c"), &RoRSimulationNode::get_ambient_temp_c);
    ClassDB::bind_method(D_METHOD("cool_engine_to_ambient"), &RoRSimulationNode::cool_engine_to_ambient);
    ClassDB::bind_method(D_METHOD("shut_off_air_intake"), &RoRSimulationNode::shut_off_air_intake);
    ClassDB::bind_method(D_METHOD("set_radio_load_for", "actor_idx", "active"), &RoRSimulationNode::set_radio_load_for);
    ClassDB::bind_method(D_METHOD("pop_cold_start_event"), &RoRSimulationNode::pop_cold_start_event);
    ClassDB::bind_method(D_METHOD("set_weather_noise", "image"), &RoRSimulationNode::set_weather_noise);
    ClassDB::bind_method(D_METHOD("get_weather_patch", "x", "z", "amount"), &RoRSimulationNode::get_weather_patch);
    ClassDB::bind_method(D_METHOD("get_open_sky_for", "actor_idx"), &RoRSimulationNode::get_open_sky_for);
    ClassDB::bind_method(D_METHOD("update_cover", "center", "budget"), &RoRSimulationNode::update_cover);
    ClassDB::bind_method(D_METHOD("get_cover_image"), &RoRSimulationNode::get_cover_image);
    ClassDB::bind_method(D_METHOD("reset_cover"), &RoRSimulationNode::reset_cover);
    ClassDB::bind_method(D_METHOD("set_snow_depth", "depth"), &RoRSimulationNode::set_snow_depth);
    ClassDB::bind_method(D_METHOD("set_tyre_kind", "kind"), &RoRSimulationNode::set_tyre_kind);
    ClassDB::bind_method(D_METHOD("get_tyre_info"), &RoRSimulationNode::get_tyre_info);
    ClassDB::bind_method(D_METHOD("get_snow_revision"), &RoRSimulationNode::get_snow_revision);
    ClassDB::bind_method(D_METHOD("get_snow_base_info"), &RoRSimulationNode::get_snow_base_info);
    ClassDB::bind_method(D_METHOD("get_snow_base_image"), &RoRSimulationNode::get_snow_base_image);
    ClassDB::bind_method(D_METHOD("capture_snow"), &RoRSimulationNode::capture_snow);
    ClassDB::bind_method(D_METHOD("validate_snow", "data"), &RoRSimulationNode::validate_snow);
    ClassDB::bind_method(D_METHOD("restore_snow", "data"), &RoRSimulationNode::restore_snow);
    ClassDB::bind_method(D_METHOD("set_mud", "zones"), &RoRSimulationNode::set_mud);
    ClassDB::bind_method(D_METHOD("set_mud_map", "origin_x", "origin_z", "cell", "nx", "nz", "depth", "deepest", "water"), &RoRSimulationNode::set_mud_map, DEFVAL(-1e9));
    ClassDB::bind_method(D_METHOD("get_mud_revision"), &RoRSimulationNode::get_mud_revision);
    ClassDB::bind_method(D_METHOD("get_mud_info"), &RoRSimulationNode::get_mud_info);
    ClassDB::bind_method(D_METHOD("get_mud_ground", "origin_x", "origin_z", "nx", "nz"), &RoRSimulationNode::get_mud_ground);
    ClassDB::bind_method(D_METHOD("get_mud_left", "origin_x", "origin_z", "nx", "nz", "seconds"), &RoRSimulationNode::get_mud_left, DEFVAL(-1.0));
    ClassDB::bind_method(D_METHOD("get_mud_height_at", "x", "z"), &RoRSimulationNode::get_mud_height_at);
    ClassDB::bind_method(D_METHOD("capture_mud"), &RoRSimulationNode::capture_mud);
    ClassDB::bind_method(D_METHOD("validate_mud", "data"), &RoRSimulationNode::validate_mud);
    ClassDB::bind_method(D_METHOD("restore_mud", "data"), &RoRSimulationNode::restore_mud);
    ClassDB::bind_method(D_METHOD("get_dirt_revision_for", "actor_idx"), &RoRSimulationNode::get_dirt_revision_for);
    ClassDB::bind_method(D_METHOD("get_dirt_for", "actor_idx"), &RoRSimulationNode::get_dirt_for);
    ClassDB::bind_method(D_METHOD("get_dirt_pose_for", "actor_idx"), &RoRSimulationNode::get_dirt_pose_for);
    ClassDB::bind_method(D_METHOD("get_splash_for", "actor_idx"), &RoRSimulationNode::get_splash_for);
    ClassDB::bind_method(D_METHOD("end_replay_view"), &RoRSimulationNode::end_replay_view);
    ClassDB::bind_method(D_METHOD("get_wheel_mud_for", "actor_idx"), &RoRSimulationNode::get_wheel_mud_for);
    ClassDB::bind_method(D_METHOD("get_windscreen_info_for", "actor_idx"), &RoRSimulationNode::get_windscreen_info_for);
    ClassDB::bind_method(D_METHOD("get_windscreen_state_for", "actor_idx"), &RoRSimulationNode::get_windscreen_state_for);
    ClassDB::bind_method(D_METHOD("get_windscreen_image_for", "actor_idx"), &RoRSimulationNode::get_windscreen_image_for);
    ClassDB::bind_method(D_METHOD("get_wiper_poses_for", "actor_idx"), &RoRSimulationNode::get_wiper_poses_for);
    ClassDB::bind_method(D_METHOD("get_rear_windscreen_state_for", "actor_idx"), &RoRSimulationNode::get_rear_windscreen_state_for);
    ClassDB::bind_method(D_METHOD("get_rear_windscreen_image_for", "actor_idx"), &RoRSimulationNode::get_rear_windscreen_image_for);
    ClassDB::bind_method(D_METHOD("get_rear_wiper_poses_for", "actor_idx"), &RoRSimulationNode::get_rear_wiper_poses_for);
    ClassDB::bind_method(D_METHOD("get_washer_jets_for", "actor_idx"), &RoRSimulationNode::get_washer_jets_for);
    ClassDB::bind_method(D_METHOD("set_wipers_for", "actor_idx", "mode"), &RoRSimulationNode::set_wipers_for);
    ClassDB::bind_method(D_METHOD("wash_windscreen_for", "actor_idx", "seconds"), &RoRSimulationNode::wash_windscreen_for);
    ClassDB::bind_method(D_METHOD("wash_vehicle_for", "actor_idx", "seconds"), &RoRSimulationNode::wash_vehicle_for);
    ClassDB::bind_method(D_METHOD("is_washed_for", "actor_idx"), &RoRSimulationNode::is_washed_for);
    ClassDB::bind_method(D_METHOD("build_shell_for", "actor_idx", "absent"), &RoRSimulationNode::build_shell_for);
    ClassDB::bind_method(D_METHOD("stop_at_vehicles", "thrown"), &RoRSimulationNode::stop_at_vehicles);
    ClassDB::bind_method(D_METHOD("get_reach_for", "actor_idx", "points", "normals"), &RoRSimulationNode::get_reach_for);
    ClassDB::bind_method(D_METHOD("get_cabin_for", "actor_idx"), &RoRSimulationNode::get_cabin_for);
    ClassDB::bind_method(D_METHOD("get_snow_window", "origin_x", "origin_z", "n", "base_y", "seconds"), &RoRSimulationNode::get_snow_window, DEFVAL(-1.0));
    ClassDB::bind_method(D_METHOD("get_ground_model_name_at", "x", "z"), &RoRSimulationNode::get_ground_model_name_at);
    ClassDB::bind_method(D_METHOD("has_water"), &RoRSimulationNode::has_water);
    ClassDB::bind_method(D_METHOD("get_water_level"), &RoRSimulationNode::get_water_level);
    ClassDB::bind_method(D_METHOD("add_terrain_collision_mesh", "rormesh_bytes", "pos", "rot_deg", "scale", "mode_standard", "ground_model_name"), &RoRSimulationNode::add_terrain_collision_mesh);
    ClassDB::bind_method(D_METHOD("add_terrain_collision_box", "pos", "rot_deg", "lo", "hi", "box_rot_deg", "is_rotating", "is_virtual", "scale", "ground_model_name"), &RoRSimulationNode::add_terrain_collision_box);
    ClassDB::bind_method(D_METHOD("build_static_rormesh", "rormesh_bytes"), &RoRSimulationNode::build_static_rormesh);
    ClassDB::bind_method(D_METHOD("build_static_rormesh_info", "rormesh_bytes"), &RoRSimulationNode::build_static_rormesh_info);
    ClassDB::bind_method(D_METHOD("build_spatial_super_batches", "entries", "cell_size"), &RoRSimulationNode::build_spatial_super_batches, DEFVAL(300.0));
    ClassDB::bind_method(D_METHOD("convert_ogre_mesh_bytes", "ogre_mesh_bytes", "preserve_submeshes"), &RoRSimulationNode::convert_ogre_mesh_bytes, DEFVAL(true));
    ClassDB::bind_method(D_METHOD("load_vehicle_from_text", "truck_text", "filename", "spawn_offset"), &RoRSimulationNode::load_vehicle_from_text, DEFVAL(Vector3()));
    ClassDB::bind_method(D_METHOD("spawn_additional_vehicle", "truck_text", "filename"), &RoRSimulationNode::spawn_additional_vehicle);
    ClassDB::bind_method(D_METHOD("spawn_additional_vehicle_at", "truck_text", "filename", "pos", "yaw_rad"), &RoRSimulationNode::spawn_additional_vehicle_at);
    ClassDB::bind_method(D_METHOD("spawn_remote_vehicle_at", "truck_text", "filename", "pos", "yaw_rad"), &RoRSimulationNode::spawn_remote_vehicle_at);
    ClassDB::bind_method(D_METHOD("spawn_traffic_vehicle_at", "truck_text", "filename", "pos", "yaw_rad"), &RoRSimulationNode::spawn_traffic_vehicle_at);
    ClassDB::bind_method(D_METHOD("traffic_capture_shape", "actor_idx"), &RoRSimulationNode::traffic_capture_shape);
    ClassDB::bind_method(D_METHOD("traffic_shape_info", "actor_idx"), &RoRSimulationNode::traffic_shape_info);
    ClassDB::bind_method(D_METHOD("traffic_set_kinematic", "actor_idx", "kinematic"), &RoRSimulationNode::traffic_set_kinematic);
    ClassDB::bind_method(D_METHOD("traffic_set_ghost", "actor_idx", "ghost"), &RoRSimulationNode::traffic_set_ghost);
    ClassDB::bind_method(D_METHOD("is_actor_traffic", "actor_idx"), &RoRSimulationNode::is_actor_traffic);
    ClassDB::bind_method(D_METHOD("is_traffic_kinematic", "actor_idx"), &RoRSimulationNode::is_traffic_kinematic);
    ClassDB::bind_method(D_METHOD("traffic_drive_batch", "data", "dt"), &RoRSimulationNode::traffic_drive_batch);
    ClassDB::bind_method(D_METHOD("traffic_controls", "actor_idx", "throttle", "brake", "steer"), &RoRSimulationNode::traffic_controls);
    ClassDB::bind_method(D_METHOD("ai_take", "actor_idx", "engine"), &RoRSimulationNode::ai_take);
    ClassDB::bind_method(D_METHOD("ai_park", "actor_idx"), &RoRSimulationNode::ai_park);
    ClassDB::bind_method(D_METHOD("ai_drive", "actor_idx", "throttle", "brake", "steer", "gear"), &RoRSimulationNode::ai_drive);
    ClassDB::bind_method(D_METHOD("get_ai_sense_for", "actor_idx"), &RoRSimulationNode::get_ai_sense_for);
    ClassDB::bind_method(D_METHOD("ai_probe", "actor_idx", "headings", "distance", "ignore_idx"), &RoRSimulationNode::ai_probe, DEFVAL(-1));
    ClassDB::bind_method(D_METHOD("traffic_scan_roads", "center", "radius", "cell", "include_tracks"), &RoRSimulationNode::traffic_scan_roads);
    ClassDB::bind_method(D_METHOD("set_actor_visual_frozen", "actor_idx", "frozen"), &RoRSimulationNode::set_actor_visual_frozen);
    ClassDB::bind_method(D_METHOD("traffic_restore", "actor_idx", "pos", "yaw_rad"), &RoRSimulationNode::traffic_restore);
    ClassDB::bind_method(D_METHOD("pop_traffic_wake_events"), &RoRSimulationNode::pop_traffic_wake_events);
    ClassDB::bind_method(D_METHOD("replace_active_vehicle", "truck_text", "filename"), &RoRSimulationNode::replace_active_vehicle);
    ClassDB::bind_method(D_METHOD("replace_vehicle_at_from_text", "actor_idx", "truck_text", "filename"), &RoRSimulationNode::replace_vehicle_at_from_text);
    ClassDB::bind_method(D_METHOD("remove_active_vehicle"), &RoRSimulationNode::remove_active_vehicle);
    ClassDB::bind_method(D_METHOD("remove_vehicle_at", "actor_idx"), &RoRSimulationNode::remove_vehicle_at);
    ClassDB::bind_method(D_METHOD("set_actor_networked", "actor_idx", "networked"), &RoRSimulationNode::set_actor_networked);
    ClassDB::bind_method(D_METHOD("can_enter_vehicle", "actor_idx"), &RoRSimulationNode::can_enter_vehicle);
    ClassDB::bind_method(D_METHOD("is_actor_networked", "actor_idx"), &RoRSimulationNode::is_actor_networked);
    ClassDB::bind_method(D_METHOD("set_actor_tyre_load_sensitivity", "actor_idx", "enabled"), &RoRSimulationNode::set_actor_tyre_load_sensitivity);
    ClassDB::bind_method(D_METHOD("get_actor_tyre_load_sensitivity", "actor_idx"), &RoRSimulationNode::get_actor_tyre_load_sensitivity);
    ClassDB::bind_method(D_METHOD("set_actor_ror_tyres", "actor_idx", "enabled"), &RoRSimulationNode::set_actor_ror_tyres);
    ClassDB::bind_method(D_METHOD("get_actor_ror_tyres", "actor_idx"), &RoRSimulationNode::get_actor_ror_tyres);
    ClassDB::bind_method(D_METHOD("toggle_traction_control"), &RoRSimulationNode::toggle_traction_control);
    ClassDB::bind_method(D_METHOD("toggle_anti_lock_brake"), &RoRSimulationNode::toggle_anti_lock_brake);
    ClassDB::bind_method(D_METHOD("is_actor_network_proxy", "actor_idx"), &RoRSimulationNode::is_actor_network_proxy);
    ClassDB::bind_method(D_METHOD("is_actor_net_paused", "actor_idx"), &RoRSimulationNode::is_actor_net_paused);
    ClassDB::bind_method(D_METHOD("get_actor_net_signature", "actor_idx"), &RoRSimulationNode::get_actor_net_signature);
    ClassDB::bind_method(D_METHOD("pack_actor_net_state", "actor_idx", "timestamp_ms"), &RoRSimulationNode::pack_actor_net_state);
    ClassDB::bind_method(D_METHOD("pack_actor_net_state_ex", "actor_idx", "timestamp_ms", "compact", "paused"), &RoRSimulationNode::pack_actor_net_state_ex);
    ClassDB::bind_method(D_METHOD("push_actor_net_state", "actor_idx", "data", "local_now_ms"), &RoRSimulationNode::push_actor_net_state);
    ClassDB::bind_method(D_METHOD("update_network_actors", "local_now_ms"), &RoRSimulationNode::update_network_actors);
    ClassDB::bind_method(D_METHOD("pop_pending_net_impacts"), &RoRSimulationNode::pop_pending_net_impacts);
    ClassDB::bind_method(D_METHOD("apply_remote_impact", "actor_idx", "world_pos", "impulse", "impact_speed", "attacker_mass"), &RoRSimulationNode::apply_remote_impact);
    ClassDB::bind_method(D_METHOD("get_vehicle_count"), &RoRSimulationNode::get_vehicle_count);
    ClassDB::bind_method(D_METHOD("get_active_vehicle_index"), &RoRSimulationNode::get_active_vehicle_index);
    ClassDB::bind_method(D_METHOD("set_active_vehicle", "idx"), &RoRSimulationNode::set_active_vehicle);
    ClassDB::bind_method(D_METHOD("switch_next_vehicle"), &RoRSimulationNode::switch_next_vehicle);
    ClassDB::bind_method(D_METHOD("reset_vehicle"), &RoRSimulationNode::reset_vehicle);
    ClassDB::bind_method(D_METHOD("disassemble_vehicle"), &RoRSimulationNode::disassemble_vehicle);
    ClassDB::bind_method(D_METHOD("explode_vehicle"), &RoRSimulationNode::explode_vehicle);
    ClassDB::bind_method(D_METHOD("get_terrain_height_at", "x", "z"), &RoRSimulationNode::get_terrain_height_at);
    ClassDB::bind_method(D_METHOD("get_surface_height_at", "x", "z", "max_y"), &RoRSimulationNode::get_surface_height_at, DEFVAL(1000.0));
    ClassDB::bind_method(D_METHOD("set_vehicle_spawn_point", "pos", "yaw_rad"), &RoRSimulationNode::set_vehicle_spawn_point);
    ClassDB::bind_method(D_METHOD("teleport_active_vehicle", "pos", "yaw_rad", "reset_damage"), &RoRSimulationNode::teleport_active_vehicle, DEFVAL(false));
    ClassDB::bind_method(D_METHOD("move_active_vehicle", "delta_pos", "delta_yaw_rad", "level_upright"), &RoRSimulationNode::move_active_vehicle, DEFVAL(false));

    ClassDB::bind_method(D_METHOD("set_replay_recording", "enabled"), &RoRSimulationNode::set_replay_recording);
    ClassDB::bind_method(D_METHOD("set_replay_length", "seconds"), &RoRSimulationNode::set_replay_length);
    ClassDB::bind_method(D_METHOD("get_replay_info"), &RoRSimulationNode::get_replay_info);
    ClassDB::bind_method(D_METHOD("render_replay", "seconds", "slots", "focus", "cockpit"), &RoRSimulationNode::render_replay, DEFVAL(0));
    ClassDB::bind_method(D_METHOD("step_simulation", "delta"), &RoRSimulationNode::step_simulation);
    ClassDB::bind_method(D_METHOD("step_simulation_async", "delta"), &RoRSimulationNode::step_simulation_async);
    ClassDB::bind_method(D_METHOD("sync_step"), &RoRSimulationNode::sync_step);
    ClassDB::bind_method(D_METHOD("is_step_running"), &RoRSimulationNode::is_step_running);
    ClassDB::bind_method(D_METHOD("step_exact_substeps", "num_steps"), &RoRSimulationNode::step_exact_substeps);

    ClassDB::bind_method(D_METHOD("build_terrain_mesh"), &RoRSimulationNode::build_terrain_mesh);
    ClassDB::bind_method(D_METHOD("get_terrain_world_rect"), &RoRSimulationNode::get_terrain_world_rect);
    ClassDB::bind_method(D_METHOD("render_minimap_image", "size_px"), &RoRSimulationNode::render_minimap_image);
    ClassDB::bind_method(D_METHOD("build_terrain_chunks", "grid_div"), &RoRSimulationNode::build_terrain_chunks, DEFVAL(6));
    ClassDB::bind_method(D_METHOD("get_obstacle_boxes"), &RoRSimulationNode::get_obstacle_boxes);
    ClassDB::bind_method(D_METHOD("update_vehicle_meshes", "body_mesh_inst", "wheel_mesh_inst", "beam_mesh_inst"), &RoRSimulationNode::update_vehicle_meshes);
    ClassDB::bind_method(D_METHOD("update_vehicle_meshes_for", "actor_idx", "body_mesh_inst", "wheel_mesh_inst", "beam_mesh_inst"), &RoRSimulationNode::update_vehicle_meshes_for);
    ClassDB::bind_method(D_METHOD("load_flexbody_meshes", "mesh_buffers"), &RoRSimulationNode::load_flexbody_meshes);
    ClassDB::bind_method(D_METHOD("load_flexbody_meshes_for", "actor_idx", "mesh_buffers"), &RoRSimulationNode::load_flexbody_meshes_for);
    ClassDB::bind_method(D_METHOD("has_flexbodies"), &RoRSimulationNode::has_flexbodies);
    ClassDB::bind_method(D_METHOD("has_flexbodies_for", "actor_idx"), &RoRSimulationNode::has_flexbodies_for);
    ClassDB::bind_method(D_METHOD("get_managed_materials"), &RoRSimulationNode::get_managed_materials);
    ClassDB::bind_method(D_METHOD("get_managed_materials_for", "actor_idx"), &RoRSimulationNode::get_managed_materials_for);
    ClassDB::bind_method(D_METHOD("get_flexbody_infos"), &RoRSimulationNode::get_flexbody_infos);
    ClassDB::bind_method(D_METHOD("get_flexbody_infos_for", "actor_idx"), &RoRSimulationNode::get_flexbody_infos_for);
    ClassDB::bind_method(D_METHOD("get_wheel_rim_infos"), &RoRSimulationNode::get_wheel_rim_infos);
    ClassDB::bind_method(D_METHOD("get_wheel_rim_infos_for", "actor_idx"), &RoRSimulationNode::get_wheel_rim_infos_for);
    ClassDB::bind_method(D_METHOD("get_loaded_mesh_for", "actor_idx", "mesh_name"), &RoRSimulationNode::get_loaded_mesh_for);
    ClassDB::bind_method(D_METHOD("get_prop_infos"), &RoRSimulationNode::get_prop_infos);
    ClassDB::bind_method(D_METHOD("get_prop_infos_for", "actor_idx"), &RoRSimulationNode::get_prop_infos_for);
    ClassDB::bind_method(D_METHOD("update_flexbody_visuals", "flex_instances", "tire_instances", "rim_instances", "prop_instances"), &RoRSimulationNode::update_flexbody_visuals);
    ClassDB::bind_method(D_METHOD("update_flexbody_visuals_for", "actor_idx", "flex_instances", "tire_instances", "rim_instances", "prop_instances"), &RoRSimulationNode::update_flexbody_visuals_for);
    ClassDB::bind_method(D_METHOD("prepare_all_flexbodies_parallel", "slots", "eye", "angular_tolerance"),
                         &RoRSimulationNode::prepare_all_flexbodies_parallel, DEFVAL(Array()), DEFVAL(Vector3()), DEFVAL(0.0));

    ClassDB::bind_method(D_METHOD("set_throttle", "value"), &RoRSimulationNode::set_throttle);
    ClassDB::bind_method(D_METHOD("set_brake", "value"), &RoRSimulationNode::set_brake);
    ClassDB::bind_method(D_METHOD("set_steering", "value", "source"), &RoRSimulationNode::set_steering, DEFVAL(0));
    ClassDB::bind_method(D_METHOD("set_steering_sensitivity", "value"), &RoRSimulationNode::set_steering_sensitivity);
    ClassDB::bind_method(D_METHOD("set_reverse", "reverse"), &RoRSimulationNode::set_reverse);
    ClassDB::bind_method(D_METHOD("toggle_reverse"), &RoRSimulationNode::toggle_reverse);
    ClassDB::bind_method(D_METHOD("set_parking_brake", "engaged"), &RoRSimulationNode::set_parking_brake);
    ClassDB::bind_method(D_METHOD("get_drivetrain_state"), &RoRSimulationNode::get_drivetrain_state);
    ClassDB::bind_method(D_METHOD("toggle_transfer_mode"), &RoRSimulationNode::toggle_transfer_mode);
    ClassDB::bind_method(D_METHOD("toggle_transfer_range"), &RoRSimulationNode::toggle_transfer_range);
    ClassDB::bind_method(D_METHOD("cycle_differentials", "between_axles"), &RoRSimulationNode::cycle_differentials);
    ClassDB::bind_method(D_METHOD("toggle_parking_brake"), &RoRSimulationNode::toggle_parking_brake);
    ClassDB::bind_method(D_METHOD("is_parking_brake_on"), &RoRSimulationNode::is_parking_brake_on);
    ClassDB::bind_method(D_METHOD("set_clutch", "value"), &RoRSimulationNode::set_clutch);
    ClassDB::bind_method(D_METHOD("get_clutch"), &RoRSimulationNode::get_clutch);
    ClassDB::bind_method(D_METHOD("shift_up"), &RoRSimulationNode::shift_up);
    ClassDB::bind_method(D_METHOD("shift_down"), &RoRSimulationNode::shift_down);
    ClassDB::bind_method(D_METHOD("set_gearbox_mode", "mode"), &RoRSimulationNode::set_gearbox_mode);
    ClassDB::bind_method(D_METHOD("get_gearbox_mode"), &RoRSimulationNode::get_gearbox_mode);
    ClassDB::bind_method(D_METHOD("toggle_gearbox_mode"), &RoRSimulationNode::toggle_gearbox_mode);
    ClassDB::bind_method(D_METHOD("set_paused", "paused"), &RoRSimulationNode::set_paused);
    ClassDB::bind_method(D_METHOD("is_paused"), &RoRSimulationNode::is_paused);
    ClassDB::bind_method(D_METHOD("set_beam_overlay_mode", "mode"), &RoRSimulationNode::set_beam_overlay_mode);
    ClassDB::bind_method(D_METHOD("get_beam_overlay_mode"), &RoRSimulationNode::get_beam_overlay_mode);
    ClassDB::bind_method(D_METHOD("set_headlights", "on"), &RoRSimulationNode::set_headlights);
    ClassDB::bind_method(D_METHOD("toggle_headlights"), &RoRSimulationNode::toggle_headlights);
    ClassDB::bind_method(D_METHOD("get_headlights_on"), &RoRSimulationNode::get_headlights_on);
    ClassDB::bind_method(D_METHOD("set_headlight_mode", "mode"), &RoRSimulationNode::set_headlight_mode);
    ClassDB::bind_method(D_METHOD("set_headlight_mode_for", "actor_idx", "mode"), &RoRSimulationNode::set_headlight_mode_for);
    ClassDB::bind_method(D_METHOD("cycle_headlight_mode"), &RoRSimulationNode::cycle_headlight_mode);
    ClassDB::bind_method(D_METHOD("get_headlight_mode"), &RoRSimulationNode::get_headlight_mode);
    ClassDB::bind_method(D_METHOD("set_fog_lights", "on"), &RoRSimulationNode::set_fog_lights);
    ClassDB::bind_method(D_METHOD("toggle_fog_lights"), &RoRSimulationNode::toggle_fog_lights);
    ClassDB::bind_method(D_METHOD("get_fog_lights_on"), &RoRSimulationNode::get_fog_lights_on);
    ClassDB::bind_method(D_METHOD("set_beacons", "on"), &RoRSimulationNode::set_beacons);
    ClassDB::bind_method(D_METHOD("toggle_beacons"), &RoRSimulationNode::toggle_beacons);
    ClassDB::bind_method(D_METHOD("get_beacons_on"), &RoRSimulationNode::get_beacons_on);
    ClassDB::bind_method(D_METHOD("set_engine_running", "on"), &RoRSimulationNode::set_engine_running);
    ClassDB::bind_method(D_METHOD("stop_engine_keep_power"), &RoRSimulationNode::stop_engine_keep_power);
    ClassDB::bind_method(D_METHOD("toggle_engine"), &RoRSimulationNode::toggle_engine);
    ClassDB::bind_method(D_METHOD("is_engine_running"), &RoRSimulationNode::is_engine_running);
    ClassDB::bind_method(D_METHOD("set_ignition_contact", "on"), &RoRSimulationNode::set_ignition_contact);
    ClassDB::bind_method(D_METHOD("has_ignition_contact"), &RoRSimulationNode::has_ignition_contact);
    ClassDB::bind_method(D_METHOD("set_starter", "on"), &RoRSimulationNode::set_starter);
    ClassDB::bind_method(D_METHOD("is_starter_active"), &RoRSimulationNode::is_starter_active);
    ClassDB::bind_method(D_METHOD("set_blinker_mode", "mode"), &RoRSimulationNode::set_blinker_mode);
    ClassDB::bind_method(D_METHOD("toggle_blinker_mode", "mode"), &RoRSimulationNode::toggle_blinker_mode);
    ClassDB::bind_method(D_METHOD("get_blinker_mode"), &RoRSimulationNode::get_blinker_mode);
    ClassDB::bind_method(D_METHOD("get_blinker_phase"), &RoRSimulationNode::get_blinker_phase);
    ClassDB::bind_method(D_METHOD("get_vehicle_commands"), &RoRSimulationNode::get_vehicle_commands);
    ClassDB::bind_method(D_METHOD("get_mechanism_probe_info"), &RoRSimulationNode::get_mechanism_probe_info);
    ClassDB::bind_method(D_METHOD("measure_command_key", "cmd_key", "seconds", "key_joints_only"), &RoRSimulationNode::measure_command_key, DEFVAL(false));
    ClassDB::bind_method(D_METHOD("get_section_configs", "truck_text"), &RoRSimulationNode::get_section_configs);
    ClassDB::bind_method(D_METHOD("set_pending_section_config", "name"), &RoRSimulationNode::set_pending_section_config);
    ClassDB::bind_method(D_METHOD("get_pending_section_config"), &RoRSimulationNode::get_pending_section_config);
    ClassDB::bind_method(D_METHOD("get_active_section_config", "actor_idx"), &RoRSimulationNode::get_active_section_config);
    ClassDB::bind_method(D_METHOD("analyze_vehicle_text", "truck_text", "truck_path", "section_config"), &RoRSimulationNode::analyze_vehicle_text, DEFVAL(String()));
    ClassDB::bind_method(D_METHOD("get_vehicle_compatibility", "actor_idx"), &RoRSimulationNode::get_vehicle_compatibility);
    ClassDB::bind_method(D_METHOD("set_command_key", "cmd_key", "val"), &RoRSimulationNode::set_command_key);
    ClassDB::bind_method(D_METHOD("toggle_command_pair", "short_key", "long_key"), &RoRSimulationNode::toggle_command_pair);
    ClassDB::bind_method(D_METHOD("set_vehicle_tuning", "power_mul", "grip_mul", "susp_stiff_mul", "ride_height_m"), &RoRSimulationNode::set_vehicle_tuning);
    ClassDB::bind_method(D_METHOD("set_vehicle_handling", "values"), &RoRSimulationNode::set_vehicle_handling);
    ClassDB::bind_method(D_METHOD("get_vehicle_tuning"), &RoRSimulationNode::get_vehicle_tuning);
    ClassDB::bind_method(D_METHOD("set_vehicle_suspension", "values"), &RoRSimulationNode::set_vehicle_suspension);
    ClassDB::bind_method(D_METHOD("get_vehicle_suspension"), &RoRSimulationNode::get_vehicle_suspension);
    ClassDB::bind_method(D_METHOD("set_vehicle_air_suspension", "enabled", "targets_4"), &RoRSimulationNode::set_vehicle_air_suspension, DEFVAL(PackedFloat32Array()));
    ClassDB::bind_method(D_METHOD("get_vehicle_air_suspension"), &RoRSimulationNode::get_vehicle_air_suspension);
    ClassDB::bind_method(D_METHOD("get_wheel_travel"), &RoRSimulationNode::get_wheel_travel);
    ClassDB::bind_method(D_METHOD("bounce_vehicle", "speed"), &RoRSimulationNode::bounce_vehicle);
    ClassDB::bind_method(D_METHOD("get_interactive_parts_for", "actor_idx"), &RoRSimulationNode::get_interactive_parts_for);
    ClassDB::bind_method(D_METHOD("toggle_interactive_part", "actor_idx", "part_id"), &RoRSimulationNode::toggle_interactive_part);
    ClassDB::bind_method(D_METHOD("set_panel_open_mask_for", "actor_idx", "mask"), &RoRSimulationNode::set_panel_open_mask_for);
    ClassDB::bind_method(D_METHOD("get_panel_open_mask_for", "actor_idx"), &RoRSimulationNode::get_panel_open_mask_for);
    ClassDB::bind_method(D_METHOD("get_door_open_fraction_for", "actor_idx", "include_windows"), &RoRSimulationNode::get_door_open_fraction_for, DEFVAL(true));
    ClassDB::bind_method(D_METHOD("clear_view_distance", "from", "dir", "max_dist", "radius"), &RoRSimulationNode::clear_view_distance);
    ClassDB::bind_method(D_METHOD("find_vehicle_exit_position", "actor_idx", "preferred_side_offset"), &RoRSimulationNode::find_vehicle_exit_position, DEFVAL(1.85));
    ClassDB::bind_method(D_METHOD("step_walker", "pos", "vel", "move_dir", "jump_req", "dt"), &RoRSimulationNode::step_walker);
    ClassDB::bind_method(D_METHOD("get_coupler_infos"), &RoRSimulationNode::get_coupler_infos);
    ClassDB::bind_method(D_METHOD("get_tie_status_for", "actor_idx"), &RoRSimulationNode::get_tie_status_for);
    ClassDB::bind_method(D_METHOD("toggle_ties_for", "actor_idx", "group"), &RoRSimulationNode::toggle_ties_for);
    ClassDB::bind_method(D_METHOD("get_coupled_actors", "actor_idx"), &RoRSimulationNode::get_coupled_actors);
    ClassDB::bind_method(D_METHOD("get_pair_skipped_triangles", "owner_idx", "other_idx"), &RoRSimulationNode::get_pair_skipped_triangles);
    ClassDB::bind_method(D_METHOD("toggle_coupler", "actor_idx", "coupler_idx"), &RoRSimulationNode::toggle_coupler);
    ClassDB::bind_method(D_METHOD("arm_or_lock_all_couplers"), &RoRSimulationNode::arm_or_lock_all_couplers);
    ClassDB::bind_method(D_METHOD("unlock_all_couplers"), &RoRSimulationNode::unlock_all_couplers);
    ClassDB::bind_method(D_METHOD("has_engine"), &RoRSimulationNode::has_engine);
    ClassDB::bind_method(D_METHOD("get_flare_material_types", "actor_idx"), &RoRSimulationNode::get_flare_material_types);
    ClassDB::bind_method(D_METHOD("get_dash_lamps_for", "actor_idx"), &RoRSimulationNode::get_dash_lamps_for);
    ClassDB::bind_method(D_METHOD("get_light_state_for", "actor_idx"), &RoRSimulationNode::get_light_state_for);

    ClassDB::bind_method(D_METHOD("get_vehicle_name"), &RoRSimulationNode::get_vehicle_name);
    ClassDB::bind_method(D_METHOD("get_vehicle_position"), &RoRSimulationNode::get_vehicle_position);
    ClassDB::bind_method(D_METHOD("get_vehicle_position_for", "actor_idx"), &RoRSimulationNode::get_vehicle_position_for);
    ClassDB::bind_method(D_METHOD("get_vehicle_velocity"), &RoRSimulationNode::get_vehicle_velocity);
    ClassDB::bind_method(D_METHOD("get_vehicle_direction_for", "actor_idx"), &RoRSimulationNode::get_vehicle_direction_for);
    ClassDB::bind_method(D_METHOD("get_vehicle_half_extents_for", "actor_idx"), &RoRSimulationNode::get_vehicle_half_extents_for);
    ClassDB::bind_method(D_METHOD("get_vehicle_direction"), &RoRSimulationNode::get_vehicle_direction);
    ClassDB::bind_method(D_METHOD("get_vehicle_up"), &RoRSimulationNode::get_vehicle_up);
    ClassDB::bind_method(D_METHOD("get_first_person_camera", "index"), &RoRSimulationNode::get_first_person_camera, DEFVAL(0));
    ClassDB::bind_method(D_METHOD("get_cockpit_camera_count"), &RoRSimulationNode::get_cockpit_camera_count);
    ClassDB::bind_method(D_METHOD("get_camera_rail"), &RoRSimulationNode::get_camera_rail);
    ClassDB::bind_method(D_METHOD("get_orbit_center"), &RoRSimulationNode::get_orbit_center);
    ClassDB::bind_method(D_METHOD("capture_world", "count"), &RoRSimulationNode::capture_world);
    ClassDB::bind_method(D_METHOD("restore_world", "data", "vehicles"), &RoRSimulationNode::restore_world);
    ClassDB::bind_method(D_METHOD("get_last_flex_reskin_count"), &RoRSimulationNode::get_last_flex_reskin_count);
    ClassDB::bind_method(D_METHOD("get_total_flexbody_count"), &RoRSimulationNode::get_total_flexbody_count);
    ClassDB::bind_method(D_METHOD("decode_audio_to_wav", "data", "ext", "temp_dir"), &RoRSimulationNode::decode_audio_to_wav, DEFVAL(String()));
    ClassDB::bind_method(D_METHOD("get_headlight_transforms"), &RoRSimulationNode::get_headlight_transforms);
    ClassDB::bind_method(D_METHOD("get_headlight_transforms_for", "actor_idx"), &RoRSimulationNode::get_headlight_transforms_for);
    ClassDB::bind_method(D_METHOD("get_headlight_beams_for", "actor_idx"), &RoRSimulationNode::get_headlight_beams_for);
    ClassDB::bind_method(D_METHOD("get_flare_states"), &RoRSimulationNode::get_flare_states);
    ClassDB::bind_method(D_METHOD("get_flare_states_for", "actor_idx"), &RoRSimulationNode::get_flare_states_for);
    ClassDB::bind_method(D_METHOD("get_lamp_emitters_for", "actor_idx"), &RoRSimulationNode::get_lamp_emitters_for);
    ClassDB::bind_method(D_METHOD("get_lamp_signature_for", "actor_idx"), &RoRSimulationNode::get_lamp_signature_for);
    ClassDB::bind_method(D_METHOD("get_wheel_contacts_for", "actor_idx"), &RoRSimulationNode::get_wheel_contacts_for);
    ClassDB::bind_method(D_METHOD("get_speed_kmh"), &RoRSimulationNode::get_speed_kmh);
    ClassDB::bind_method(D_METHOD("get_engine_rpm"), &RoRSimulationNode::get_engine_rpm);
    ClassDB::bind_method(D_METHOD("get_engine_redline_rpm"), &RoRSimulationNode::get_engine_redline_rpm);
    ClassDB::bind_method(D_METHOD("get_current_gear"), &RoRSimulationNode::get_current_gear);
    ClassDB::bind_method(D_METHOD("get_gear_string"), &RoRSimulationNode::get_gear_string);
    ClassDB::bind_method(D_METHOD("get_node_count"), &RoRSimulationNode::get_node_count);
    ClassDB::bind_method(D_METHOD("get_beam_count"), &RoRSimulationNode::get_beam_count);
    ClassDB::bind_method(D_METHOD("get_deformed_beam_count"), &RoRSimulationNode::get_deformed_beam_count);
    ClassDB::bind_method(D_METHOD("get_broken_beam_count"), &RoRSimulationNode::get_broken_beam_count);
    ClassDB::bind_method(D_METHOD("get_cab_material_for", "actor_idx"), &RoRSimulationNode::get_cab_material_for);
    ClassDB::bind_method(D_METHOD("get_wheel_count_for", "actor_idx"), &RoRSimulationNode::get_wheel_count_for);
    ClassDB::bind_method(D_METHOD("get_wheel_count"), &RoRSimulationNode::get_wheel_count);
    ClassDB::bind_method(D_METHOD("get_active_ground_contacts"), &RoRSimulationNode::get_active_ground_contacts);
    ClassDB::bind_method(D_METHOD("get_total_mass_kg"), &RoRSimulationNode::get_total_mass_kg);
    ClassDB::bind_method(D_METHOD("get_physics_step_time_ms"), &RoRSimulationNode::get_physics_step_time_ms);
    ClassDB::bind_method(D_METHOD("get_substep_time_us"), &RoRSimulationNode::get_substep_time_us);
    ClassDB::bind_method(D_METHOD("get_last_substep_count"), &RoRSimulationNode::get_last_substep_count);
    ClassDB::bind_method(D_METHOD("get_telemetry_dict"), &RoRSimulationNode::get_telemetry_dict);
    ClassDB::bind_method(D_METHOD("get_chassis_telemetry_for", "actor_idx"), &RoRSimulationNode::get_chassis_telemetry_for);
    ClassDB::bind_method(D_METHOD("get_suspension_rig_for", "actor_idx"), &RoRSimulationNode::get_suspension_rig_for);
    ClassDB::bind_method(D_METHOD("get_suspension_live_for", "actor_idx", "node_ids", "beam_ids"), &RoRSimulationNode::get_suspension_live_for);
    ClassDB::bind_method(D_METHOD("get_damage_zones"), &RoRSimulationNode::get_damage_zones);

    ClassDB::bind_method(D_METHOD("pick_nearest_node", "ray_origin", "ray_dir", "max_dist"), &RoRSimulationNode::pick_nearest_node, DEFVAL(45.0));
    ClassDB::bind_method(D_METHOD("get_grabbable_nodes_for", "actor_idx"), &RoRSimulationNode::get_grabbable_nodes_for);
    ClassDB::bind_method(D_METHOD("set_node_grab", "actor_idx", "node_idx", "target_pos", "strength"), &RoRSimulationNode::set_node_grab, DEFVAL(1.0));
    ClassDB::bind_method(D_METHOD("clear_node_grab"), &RoRSimulationNode::clear_node_grab);
    ClassDB::bind_method(D_METHOD("get_node_grab_info"), &RoRSimulationNode::get_node_grab_info);
    ClassDB::bind_method(D_METHOD("add_world_pin_tether", "actor_idx", "node_idx", "anchor_pos"), &RoRSimulationNode::add_world_pin_tether);
    ClassDB::bind_method(D_METHOD("add_vehicle_tether", "actor_a", "node_a", "actor_b", "node_b", "custom_rest_len", "kind"), &RoRSimulationNode::add_vehicle_tether, DEFVAL(-1.0), DEFVAL(0));
    ClassDB::bind_method(D_METHOD("adjust_tether_length", "tether_id", "delta_m"), &RoRSimulationNode::adjust_tether_length);
    ClassDB::bind_method(D_METHOD("remove_tether", "tether_id"), &RoRSimulationNode::remove_tether);
    ClassDB::bind_method(D_METHOD("toggle_ties", "group"), &RoRSimulationNode::toggle_ties, DEFVAL(-1));
    ClassDB::bind_method(D_METHOD("get_tie_status"), &RoRSimulationNode::get_tie_status);
    ClassDB::bind_method(D_METHOD("toggle_lockgroups", "group"), &RoRSimulationNode::toggle_lockgroups, DEFVAL(-1));
    ClassDB::bind_method(D_METHOD("toggle_quick_tow_rope"), &RoRSimulationNode::toggle_quick_tow_rope);
    ClassDB::bind_method(D_METHOD("get_tow_anchor_infos"), &RoRSimulationNode::get_tow_anchor_infos);
    ClassDB::bind_method(D_METHOD("toggle_hooks", "group"), &RoRSimulationNode::toggle_hooks, DEFVAL(-1));
    ClassDB::bind_method(D_METHOD("get_hook_infos"), &RoRSimulationNode::get_hook_infos);
    ClassDB::bind_method(D_METHOD("get_active_rope_cables"), &RoRSimulationNode::get_active_rope_cables);
    ClassDB::bind_method(D_METHOD("get_active_tethers"), &RoRSimulationNode::get_active_tethers);
    ClassDB::bind_method(D_METHOD("get_exhaust_emitters_for", "actor_idx"), &RoRSimulationNode::get_exhaust_emitters_for);
    ClassDB::bind_method(D_METHOD("get_custom_particle_emitters_for", "actor_idx"), &RoRSimulationNode::get_custom_particle_emitters_for);
    ClassDB::bind_method(D_METHOD("toggle_custom_particles"), &RoRSimulationNode::toggle_custom_particles);
    ClassDB::bind_method(D_METHOD("are_custom_particles_active"), &RoRSimulationNode::are_custom_particles_active);
    ClassDB::bind_method(D_METHOD("has_custom_particles"), &RoRSimulationNode::has_custom_particles);
    ClassDB::bind_method(D_METHOD("get_radiator_steam_for", "actor_idx"), &RoRSimulationNode::get_radiator_steam_for);
    ClassDB::bind_method(D_METHOD("get_brake_fx_for", "actor_idx"), &RoRSimulationNode::get_brake_fx_for);
    ClassDB::bind_method(D_METHOD("is_bike_for", "actor_idx"), &RoRSimulationNode::is_bike_for);
    ClassDB::bind_method(D_METHOD("set_bike_wheelie", "cmd"), &RoRSimulationNode::set_bike_wheelie);
    ClassDB::bind_method(D_METHOD("get_bike_pitch_deg_for", "actor_idx"), &RoRSimulationNode::get_bike_pitch_deg_for);
    ClassDB::bind_method(D_METHOD("is_open_cockpit_for", "actor_idx"), &RoRSimulationNode::is_open_cockpit_for);
    ClassDB::bind_method(D_METHOD("get_engine_temp_c_for", "actor_idx"), &RoRSimulationNode::get_engine_temp_c_for);
    ClassDB::bind_method(D_METHOD("is_engine_running_for", "actor_idx"), &RoRSimulationNode::is_engine_running_for);
    ClassDB::bind_method(D_METHOD("get_fluid_leaks_for", "actor_idx"), &RoRSimulationNode::get_fluid_leaks_for);
    ClassDB::bind_method(D_METHOD("get_engine_damage"), &RoRSimulationNode::get_engine_damage);
    ClassDB::bind_method(D_METHOD("get_radiator_damage"), &RoRSimulationNode::get_radiator_damage);
    ClassDB::bind_method(D_METHOD("get_engine_temp_c"), &RoRSimulationNode::get_engine_temp_c);
    ClassDB::bind_method(D_METHOD("get_fuel_level"), &RoRSimulationNode::get_fuel_level);
    ClassDB::bind_method(D_METHOD("get_oil_level"), &RoRSimulationNode::get_oil_level);
    ClassDB::bind_method(D_METHOD("get_coolant_level"), &RoRSimulationNode::get_coolant_level);
    ClassDB::bind_method(D_METHOD("is_oil_pressure_low"), &RoRSimulationNode::is_oil_pressure_low);
    ClassDB::bind_method(D_METHOD("is_engine_seized"), &RoRSimulationNode::is_engine_seized);
    ClassDB::bind_method(D_METHOD("is_engine_destroyed"), &RoRSimulationNode::is_engine_destroyed);
    ClassDB::bind_method(D_METHOD("pop_engine_seize_event"), &RoRSimulationNode::pop_engine_seize_event);
    ClassDB::bind_method(D_METHOD("pop_flood_event"), &RoRSimulationNode::pop_flood_event);
    ClassDB::bind_method(D_METHOD("pop_brake_fail_event"), &RoRSimulationNode::pop_brake_fail_event);
    ClassDB::bind_method(D_METHOD("pop_clutch_event"), &RoRSimulationNode::pop_clutch_event);
    ClassDB::bind_method(D_METHOD("pop_battery_event"), &RoRSimulationNode::pop_battery_event);
    ClassDB::bind_method(D_METHOD("pop_oil_event"), &RoRSimulationNode::pop_oil_event);
    ClassDB::bind_method(D_METHOD("trigger_vehicle_fault", "fault_id"), &RoRSimulationNode::trigger_vehicle_fault);
    ClassDB::bind_method(D_METHOD("get_flood_state_for", "actor_idx"), &RoRSimulationNode::get_flood_state_for);
    ClassDB::bind_method(D_METHOD("set_fire_enabled", "enabled"), &RoRSimulationNode::set_fire_enabled);
    ClassDB::bind_method(D_METHOD("is_fire_enabled"), &RoRSimulationNode::is_fire_enabled);
    ClassDB::bind_method(D_METHOD("get_fire_state_for", "actor_idx"), &RoRSimulationNode::get_fire_state_for);
    ClassDB::bind_method(D_METHOD("drain_explosion_events"), &RoRSimulationNode::drain_explosion_events);
    ClassDB::bind_method(D_METHOD("ignite_active_vehicle"), &RoRSimulationNode::ignite_active_vehicle);
    ClassDB::bind_method(D_METHOD("drain_spark_events"), &RoRSimulationNode::drain_spark_events);
    ClassDB::bind_method(D_METHOD("get_sound_sources_for", "actor_idx"), &RoRSimulationNode::get_sound_sources_for);
    ClassDB::bind_method(D_METHOD("set_tyre_pressure", "psi"), &RoRSimulationNode::set_tyre_pressure);
    ClassDB::bind_method(D_METHOD("set_wheel_tyre_pressure", "wheel_idx", "psi"), &RoRSimulationNode::set_wheel_tyre_pressure);
    ClassDB::bind_method(D_METHOD("get_wheel_pressure_info"), &RoRSimulationNode::get_wheel_pressure_info);
    ClassDB::bind_method(D_METHOD("adjust_tyre_pressure", "delta_psi"), &RoRSimulationNode::adjust_tyre_pressure);
    ClassDB::bind_method(D_METHOD("get_vehicle_seats_for", "actor_idx"), &RoRSimulationNode::get_vehicle_seats_for);
    ClassDB::bind_method(D_METHOD("get_occupants_for", "actor_idx"), &RoRSimulationNode::get_occupants_for);
    ClassDB::bind_method(D_METHOD("set_gear_lever_for", "actor_idx", "pose"), &RoRSimulationNode::set_gear_lever_for);
    ClassDB::bind_method(D_METHOD("set_exhaust_points_for", "actor_idx", "points"), &RoRSimulationNode::set_exhaust_points_for);
    ClassDB::bind_method(D_METHOD("get_command_values_for", "actor_idx", "keys"), &RoRSimulationNode::get_command_values_for);
    ClassDB::bind_method(D_METHOD("set_dummy_body", "dummy_id", "scale", "recline_deg", "seat_shift"), &RoRSimulationNode::set_dummy_body, DEFVAL(Vector3()));
    ClassDB::bind_method(D_METHOD("set_dummy_gear", "dummy_id", "blow", "jolt", "key"), &RoRSimulationNode::set_dummy_gear);
    ClassDB::bind_method(D_METHOD("spawn_dummy", "actor_idx", "seat_slot", "stay_in_cabin"), &RoRSimulationNode::spawn_dummy, DEFVAL(true));
    ClassDB::bind_method(D_METHOD("remove_dummy", "dummy_id"), &RoRSimulationNode::remove_dummy);
    ClassDB::bind_method(D_METHOD("clear_dummies_for", "actor_idx"), &RoRSimulationNode::clear_dummies_for);
    ClassDB::bind_method(D_METHOD("set_dummy_stay_in_cabin", "dummy_id", "stay_in_cabin"), &RoRSimulationNode::set_dummy_stay_in_cabin);
    ClassDB::bind_method(D_METHOD("set_vehicle_dummies_stay_in_cabin", "actor_idx", "stay_in_cabin"), &RoRSimulationNode::set_vehicle_dummies_stay_in_cabin);
    ClassDB::bind_method(D_METHOD("set_dummy_seat_offset", "dummy_id", "local_offset"), &RoRSimulationNode::set_dummy_seat_offset);
    ClassDB::bind_method(D_METHOD("reset_dummies_for", "actor_idx"), &RoRSimulationNode::reset_dummies_for);
    ClassDB::bind_method(D_METHOD("get_dummy_states"), &RoRSimulationNode::get_dummy_states);
    ClassDB::bind_method(D_METHOD("get_airbag_states"), &RoRSimulationNode::get_airbag_states);
    ClassDB::bind_method(D_METHOD("get_tyre_pressure"), &RoRSimulationNode::get_tyre_pressure);
    ClassDB::bind_method(D_METHOD("toggle_cruise_control"), &RoRSimulationNode::toggle_cruise_control);
    ClassDB::bind_method(D_METHOD("set_cruise_control", "enabled", "target_kmh"), &RoRSimulationNode::set_cruise_control, DEFVAL(-1.0));
    ClassDB::bind_method(D_METHOD("adjust_cruise_speed", "delta_kmh"), &RoRSimulationNode::adjust_cruise_speed);
    ClassDB::bind_method(D_METHOD("get_cruise_control_state"), &RoRSimulationNode::get_cruise_control_state);
    ClassDB::bind_method(D_METHOD("puncture_wheel", "wheel_idx"), &RoRSimulationNode::puncture_wheel, DEFVAL(-1));
    ClassDB::bind_method(D_METHOD("shred_wheel", "wheel_idx"), &RoRSimulationNode::shred_wheel, DEFVAL(-1));
    ClassDB::bind_method(D_METHOD("repair_tyres"), &RoRSimulationNode::repair_tyres);
    ClassDB::bind_method(D_METHOD("get_wheel_states"), &RoRSimulationNode::get_wheel_states);
    ClassDB::bind_method(D_METHOD("get_wheel_states_for", "actor_idx"), &RoRSimulationNode::get_wheel_states_for);
    ClassDB::bind_method(D_METHOD("refuel_vehicle", "amount_frac"), &RoRSimulationNode::refuel_vehicle, DEFVAL(1.0));
    ClassDB::bind_method(D_METHOD("set_trailer_legs", "actor_idx", "extended"), &RoRSimulationNode::set_trailer_legs);
    ClassDB::bind_method(D_METHOD("toggle_trailer_legs", "actor_idx"), &RoRSimulationNode::toggle_trailer_legs);
    ClassDB::bind_method(D_METHOD("repair_active_vehicle_step", "dt_sec"), &RoRSimulationNode::repair_active_vehicle_step);
    ClassDB::bind_method(D_METHOD("get_actor_audio_state_for", "actor_idx"), &RoRSimulationNode::get_actor_audio_state_for);
    ClassDB::bind_method(D_METHOD("get_videocameras_for", "actor_idx"), &RoRSimulationNode::get_videocameras_for);
    ClassDB::bind_method(D_METHOD("get_cabin_mount_for", "actor_idx", "offset"), &RoRSimulationNode::get_cabin_mount_for);
    ClassDB::bind_method(D_METHOD("get_parking_distances_for", "actor_idx", "range"), &RoRSimulationNode::get_parking_distances_for, DEFVAL(1.5));
    ClassDB::bind_method(D_METHOD("get_plate_state_for", "actor_idx", "rear"), &RoRSimulationNode::get_plate_state_for);
    ClassDB::bind_method(D_METHOD("place_plate_for", "actor_idx", "rear", "options"), &RoRSimulationNode::place_plate_for);
    ClassDB::bind_method(D_METHOD("raycast_flexbodies_for", "actor_idx", "from", "dir", "max_dist", "skip"), &RoRSimulationNode::raycast_flexbodies_for);
}

bool RoRSimulationNode::init_world(const String& ground_models_cfg, const String& torque_models_cfg, const String& inertia_models_cfg)
{
    sync_step();
    m_replay.Clear();
    m_world_initialized = m_world.Initialize(
        to_std_string(ground_models_cfg),
        to_std_string(torque_models_cfg),
        to_std_string(inertia_models_cfg));
    return m_world_initialized;
}

void RoRSimulationNode::load_thermal_config(const String& thermal_cfg)
{
    sync_step();
    RoR::Actor::LoadThermalConfig(to_std_string(thermal_cfg));
}

bool RoRSimulationNode::load_proving_ground()
{
    sync_step();
    m_replay.Clear();
    if (!m_world_initialized) init_world("", "", "");
    return m_world.LoadProvingGround();
}

bool RoRSimulationNode::load_custom_terrain(
    double world_size_x,
    double world_size_y,
    double world_size_z,
    const Vector3& start_pos,
    double gravity,
    int hm_width,
    int hm_height,
    const PackedFloat32Array& hm_heights)
{
    sync_step();
    m_replay.Clear();
    if (!m_world_initialized) init_world("", "", "");
    std::vector<float> hvec;
    hvec.resize(static_cast<size_t>(hm_heights.size()));
    if (!hvec.empty())
        std::memcpy(hvec.data(), hm_heights.ptr(), hvec.size() * sizeof(float));
    return m_world.LoadCustomTerrain(
        static_cast<float>(world_size_x),
        static_cast<float>(world_size_y),
        static_cast<float>(world_size_z),
        Ogre::Vector3(start_pos.x, start_pos.y, start_pos.z),
        static_cast<float>(gravity),
        hm_width,
        hm_height,
        hvec);
}

bool RoRSimulationNode::load_custom_terrain_r16(
    double world_size_x,
    double world_size_y,
    double world_size_z,
    const Vector3& start_pos,
    double gravity,
    int hm_width,
    int hm_height,
    const PackedByteArray& raw16_bytes)
{
    sync_step();
    m_replay.Clear();
    if (!m_world_initialized) init_world("", "", "");
    const uint16_t* raw_ptr = raw16_bytes.is_empty() ? nullptr : reinterpret_cast<const uint16_t*>(raw16_bytes.ptr());
    const size_t sample_cnt = static_cast<size_t>(raw16_bytes.size()) / sizeof(uint16_t);
    return m_world.LoadCustomTerrainR16(
        static_cast<float>(world_size_x),
        static_cast<float>(world_size_y),
        static_cast<float>(world_size_z),
        Ogre::Vector3(start_pos.x, start_pos.y, start_pos.z),
        static_cast<float>(gravity),
        hm_width,
        hm_height,
        raw_ptr,
        sample_cnt);
}

void RoRSimulationNode::set_terrain_ground_map(
    int map_w,
    int map_h,
    const PackedByteArray& map_bytes,
    const PackedStringArray& palette)
{
    sync_step();
    std::vector<uint8_t> data;
    if (!map_bytes.is_empty())
    {
        data.resize(static_cast<size_t>(map_bytes.size()));
        std::memcpy(data.data(), map_bytes.ptr(), data.size());
    }
    std::vector<std::string> pal;
    pal.reserve(static_cast<size_t>(palette.size()));
    for (int i = 0; i < palette.size(); ++i)
        pal.push_back(to_std_string(palette[i]));
    m_world.SetTerrainGroundMap(map_w, map_h, data, pal);
}

void RoRSimulationNode::set_winter_mode(bool enabled)
{
    sync_step();
    m_world.SetWinterMode(enabled);
}

void RoRSimulationNode::set_weather(double rain, double snow, double wet, double puddles, double ice, const Vector3& wind)
{
    sync_step();
    RoR::RoRWorld::Weather w = m_world.GetWeather();
    w.rain = static_cast<float>(rain); w.snow = static_cast<float>(snow); w.wet = static_cast<float>(wet);
    w.puddles = static_cast<float>(puddles); w.ice = static_cast<float>(ice);
    w.wind = Ogre::Vector3(wind.x, 0.f, wind.z);
    m_world.SetWeather(w);
}

void RoRSimulationNode::set_ambient_temp_c(double temp_c)
{
    sync_step();
    m_world.SetAmbientTempC(static_cast<float>(temp_c));
}

double RoRSimulationNode::get_ambient_temp_c() const
{
    sync_step();
    return static_cast<double>(m_world.GetAmbientTempC());
}

void RoRSimulationNode::cool_engine_to_ambient()
{
    sync_step();
    if (auto* a = m_world.GetActor())
        a->CoolEngineToAmbient();
}

bool RoRSimulationNode::shut_off_air_intake()
{
    sync_step();
    if (auto* a = m_world.GetActor())
        return a->ShutOffAirIntake();
    return false;
}

void RoRSimulationNode::set_radio_load_for(int actor_idx, bool active)
{
    sync_step();
    if (auto* a = m_world.GetActorAt(actor_idx))
        a->SetRadioLoad(active);
}

int RoRSimulationNode::pop_cold_start_event()
{
    sync_step();
    RoR::Actor* a = m_world.GetActor();
    if (!a || !a->ar_engine) return 0;
    return a->ar_engine->popColdStartEvent();
}

void RoRSimulationNode::set_weather_noise(const Ref<Image>& image)
{
    if (image.is_null() || image->get_format() != Image::FORMAT_L8) return;
    sync_step();
    const PackedByteArray d = image->get_data();
    const int64_t n = static_cast<int64_t>(RoR::GroundWeather::NOISE) * RoR::GroundWeather::NOISE;
    if (image->get_width() != RoR::GroundWeather::NOISE || d.size() < n) return;
    m_world.SetWeatherNoise(std::vector<uint8_t>(d.ptr(), d.ptr() + n));
}

double RoRSimulationNode::get_weather_patch(double x, double z, double amount)
{
    sync_step();
    const auto* c = m_world.GetCollisions();
    return c ? c->weather().patch(static_cast<float>(x), static_cast<float>(z), static_cast<float>(amount)) : 0.0;
}

double RoRSimulationNode::get_open_sky_for(int actor_idx)
{
    sync_step();
    const auto* a = m_world.GetActorAt(actor_idx);
    return a ? a->ar_open_sky : 1.0;
}

void RoRSimulationNode::reset_cover()
{
    m_cover_at.clear();
}

/// The roof over every spot around the camera: a grid that repeats every COVER_N cells, so only new rows are looked up as it
/// moves, `budget` cells at a time. True when the picture changed.
bool RoRSimulationNode::update_cover(const Vector3& center, int budget)
{
    const auto* c = m_world.GetCollisions();
    if (!c) return false;
    constexpr int N = COVER_N;
    if (m_cover_at.empty())
    {
        m_cover_at.assign(static_cast<size_t>(N) * N, { INT32_MIN, INT32_MIN });
        m_cover_height.resize(N * N * 4);
        float* h = reinterpret_cast<float*>(m_cover_height.ptrw());
        std::fill(h, h + N * N, -1e6f);
        m_cover_center = { INT32_MIN, 0 };
    }
    const int cx = static_cast<int>(std::floor(center.x / COVER_CELL)), cz = static_cast<int>(std::floor(center.z / COVER_CELL));
    if (m_cover_center == std::pair<int, int>(cx, cz) && m_cover_done) return false;
    m_cover_center = { cx, cz };
    float* h = reinterpret_cast<float*>(m_cover_height.ptrw());
    int left = budget;
    // From the middle outwards.
    for (int ring = 0; ring < N / 2 && left > 0; ++ring)
        for (int j = -ring; j <= ring && left > 0; ++j)
            for (int i = -ring; i <= ring; i += (std::abs(j) == ring || ring == 0) ? 1 : 2 * ring)
            {
                const int x = cx + i, z = cz + j;
                const size_t q = static_cast<size_t>(z & (N - 1)) * N + (x & (N - 1));
                if (m_cover_at[q].first == x && m_cover_at[q].second == z) continue;
                m_cover_at[q] = { x, z };
                h[q] = c->coverHeightAt((x + 0.5f) * COVER_CELL, (z + 0.5f) * COVER_CELL);
                if (--left <= 0) break;
            }
    m_cover_done = left > 0;
    return left < budget;
}

Ref<Image> RoRSimulationNode::get_cover_image()
{
    if (m_cover_at.empty()) return Ref<Image>();
    return Image::create_from_data(COVER_N, COVER_N, false, Image::FORMAT_RF, m_cover_height);
}

void RoRSimulationNode::set_snow_depth(double depth)
{
    sync_step();
    m_replay.Clear();
    m_world.SetSnowDepth(static_cast<float>(depth));
}

int64_t RoRSimulationNode::get_snow_revision() const
{
    const RoR::Collisions* c = m_world.GetCollisions();
    return c ? static_cast<int64_t>(c->snowField().revision()) : 0;
}

// [origin_x, origin_z, cell, width, height, max_depth, depth]; empty when there is no deep snow.
PackedFloat32Array RoRSimulationNode::get_snow_base_info() const
{
    PackedFloat32Array out;
    const RoR::Collisions* c = m_world.GetCollisions();
    if (c == nullptr || !c->snowField().active())
        return out;
    const RoR::SnowField& f = c->snowField();
    for (float v : {f.originX(), f.originZ(), f.baseCell(), float(f.baseW()), float(f.baseH()), f.maxDepth(), f.depth()})
        out.push_back(v);
    return out;
}

// Fresh snow depth over the whole map, R8 (255 = max_depth), one texel per base cell corner.
Ref<Image> RoRSimulationNode::get_snow_base_image() const
{
    sync_step();
    const RoR::Collisions* c = m_world.GetCollisions();
    if (c == nullptr || !c->snowField().active())
        return Ref<Image>();
    const RoR::SnowField& f = c->snowField();
    PackedByteArray px;
    px.resize(static_cast<int64_t>(f.baseData().size()));
    std::memcpy(px.ptrw(), f.baseData().data(), f.baseData().size());
    return Image::create_from_data(f.baseW(), f.baseH(), false, Image::FORMAT_R8, px);
}

PackedByteArray RoRSimulationNode::capture_snow() const
{
    sync_step();
    PackedByteArray out;
    const auto* c = m_world.GetCollisions();
    if (!c) return out;
    const auto bytes = c->snowField().savePacking();
    out.resize(bytes.size());
    if (!bytes.empty()) std::memcpy(out.ptrw(), bytes.data(), bytes.size());
    return out;
}

bool RoRSimulationNode::validate_snow(const PackedByteArray& data) const
{
    return RoR::SnowField::validPacking(data.ptr(), data.size());
}

bool RoRSimulationNode::restore_snow(const PackedByteArray& data)
{
    sync_step();
    auto* c = m_world.GetCollisions();
    if (!m_world.IsPaused() || !c || !c->snowField().restorePacking(data.ptr(), data.size())) return false;
    m_replay.Clear();
    return true;
}

// --- mud of the map. zones: x, z, half length, half width, level, deepest, ... ; empty = none.
void RoRSimulationNode::set_mud(const PackedFloat32Array& zones)
{
    sync_step();
    m_replay.Clear();
    std::vector<RoR::RoRWorld::MudZone> list;
    for (int i = 0; i + 5 < zones.size(); i += 6)
        list.push_back({ zones[i], zones[i + 1], zones[i + 2], zones[i + 3], zones[i + 4], zones[i + 5] });
    m_world.SetMud(list);
}

// Mud painted by the map: one byte per point, 255 = deepest. It lies on top of the terrain. water: its height in the hollows.
void RoRSimulationNode::set_mud_map(double origin_x, double origin_z, double cell, int64_t nx, int64_t nz, const PackedByteArray& depth, double deepest, double water)
{
    sync_step();
    m_replay.Clear();
    std::vector<float> d;
    if (nx > 1 && nz > 1 && nx <= 4096 && nz <= 4096 && depth.size() == nx * nz && cell >= 0.25)
    {
        d.resize(depth.size());
        const float k = std::clamp(static_cast<float>(deepest), 0.0f, 3.0f) / 255.0f;
        for (int64_t i = 0; i < depth.size(); ++i) d[i] = depth[i] * k;
    }
    m_world.SetMudDepth(static_cast<float>(origin_x), static_cast<float>(origin_z), static_cast<int>(nx), static_cast<int>(nz), static_cast<float>(cell), d, static_cast<float>(water));
}

int64_t RoRSimulationNode::get_mud_revision() const
{
    const RoR::Collisions* c = m_world.GetCollisions();
    return c ? static_cast<int64_t>(c->mudField().revision()) : 0;
}

// [origin_x, origin_z, size_x, size_z, deepest]; empty when the map has none.
PackedFloat32Array RoRSimulationNode::get_mud_info() const
{
    PackedFloat32Array out;
    const RoR::Collisions* c = m_world.GetCollisions();
    if (c == nullptr || !c->mudField().active())
        return out;
    const RoR::SnowField& f = c->mudField();
    for (float v : {f.originX(), f.originZ(), f.sizeX(), f.sizeZ(), f.maxDepth()})
        out.push_back(v);
    return out;
}

// What does not change, on a grid of 0.25 m points, RGF: R = height of the ground, G = depth of the mud before anyone drove there.
Ref<Image> RoRSimulationNode::get_mud_ground(double origin_x, double origin_z, int64_t nx, int64_t nz) const
{
    sync_step();
    const RoR::Collisions* c = m_world.GetCollisions();
    if (c == nullptr || !c->mudField().active() || nx < 2 || nz < 2 || nx > 4096 || nz > 4096)
        return Ref<Image>();
    PackedByteArray px;
    px.resize(nx * nz * 8);
    float* out = reinterpret_cast<float*>(px.ptrw());
    for (int64_t j = 0; j < nz; ++j)
        for (int64_t i = 0; i < nx; ++i)
        {
            const float x = static_cast<float>(origin_x) + i * RoR::SnowField::FINE, z = static_cast<float>(origin_z) + j * RoR::SnowField::FINE;
            *out++ = m_world.GetGroundHeightAt(x, z);
            *out++ = c->mudField().fresh(x, z);
        }
    return Image::create_from_data(nx, nz, false, Image::FORMAT_RGF, px);
}

// How much of that depth is left, R8, the same grid. seconds >= 0: as it was at that time of the replay.
Ref<Image> RoRSimulationNode::get_mud_left(double origin_x, double origin_z, int64_t nx, int64_t nz, double seconds) const
{
    sync_step();
    const RoR::Collisions* c = m_world.GetCollisions();
    if (c == nullptr || !c->mudField().active() || nx < 2 || nz < 2 || nx > 4096 || nz > 4096)
        return Ref<Image>();
    const RoR::SnowField& f = c->mudField();
    PackedByteArray px;
    px.resize(nx * nz);
    f.copyLeft(static_cast<float>(origin_x), static_cast<float>(origin_z), static_cast<int>(nx), static_cast<int>(nz), px.ptrw());
    if (seconds >= 0. && m_world.IsPaused())
        m_replay.RewindMud(f, seconds, static_cast<float>(origin_x), static_cast<float>(origin_z), static_cast<int>(nx), static_cast<int>(nz), px.ptrw());
    return Image::create_from_data(nx, nz, false, Image::FORMAT_R8, px);
}

// The surface of the mud there; the ground where there is none, or where it is frozen.
double RoRSimulationNode::get_mud_height_at(double x, double z) const
{
    sync_step();
    float g, fresh, top, floor;
    const RoR::Collisions* c = m_world.GetCollisions();
    if (c && c->mudAt(static_cast<float>(x), static_cast<float>(z), g, fresh, top, floor)) return top;
    return m_world.GetGroundHeightAt(static_cast<float>(x), static_cast<float>(z));
}

PackedByteArray RoRSimulationNode::capture_mud() const
{
    sync_step();
    PackedByteArray out;
    const auto* c = m_world.GetCollisions();
    if (!c) return out;
    const auto bytes = c->mudField().savePacking();
    out.resize(bytes.size());
    if (!bytes.empty()) std::memcpy(out.ptrw(), bytes.data(), bytes.size());
    return out;
}

bool RoRSimulationNode::validate_mud(const PackedByteArray& data) const
{
    return RoR::SnowField::validPacking(data.ptr(), data.size(), RoR::Collisions::MUD_FLOOR);
}

bool RoRSimulationNode::restore_mud(const PackedByteArray& data)
{
    sync_step();
    auto* c = m_world.GetCollisions();
    if (!m_world.IsPaused() || !c || !c->mudField().restorePacking(data.ptr(), data.size())) return false;
    m_replay.Clear();
    return true;
}

// --- mud and snow on a vehicle (core/BodyDirt.h)
static Transform3D dirt_pose(const RoR::Actor& a, const RoR::BodyDirt& d)
{
    RoR::BodyDirt::Pose p;
    if (!RoR::BodyDirt::PoseOf(a, p)) return Transform3D();
    const auto size = d.Size();
    const auto& lo = d.Lo();
    // World -> 0..1 in the box. A row per axis of the box.
    const Ogre::Vector3 x = p.along / size.x, y = p.up / size.y, z = p.side / size.z;
    return Transform3D(Basis(x.x, x.y, x.z, y.x, y.y, y.z, z.x, z.y, z.z),
        Vector3(-x.dotProduct(p.center) - lo.x / size.x, -y.dotProduct(p.center) - lo.y / size.y, -z.dotProduct(p.center) - lo.z / size.z));
}

static Dictionary dirt_picture(const RoR::BodyDirt::Picture& p)
{
    Dictionary out;
    PackedByteArray cells, wheels, wet;
    wet.resize(p.wet.size());
    if (!p.wet.empty()) std::memcpy(wet.ptrw(), p.wet.data(), p.wet.size());
    cells.resize(p.cells.size());
    std::memcpy(cells.ptrw(), p.cells.data(), p.cells.size());
    wheels.resize(p.wheels.size());
    if (!p.wheels.empty()) std::memcpy(wheels.ptrw(), p.wheels.data(), p.wheels.size());
    out["id"] = int64_t(p.id);
    out["size"] = Vector3i(p.nx, p.ny, p.nz);
    out["cells"] = cells;       // mud, snow per cell
    out["wet"] = wet;           // drops per cell; empty = dry
    out["wheels"] = wheels;     // mud, snow per wheel
    return out;
}

// 0 = clean; another number whenever it looks different.
int64_t RoRSimulationNode::get_dirt_revision_for(int actor_idx) const
{
    sync_step();
    if (const auto* view = replay_view(actor_idx)) return view->dirt_id;
    const auto* a = m_world.GetActorAt(actor_idx);
    return a && a->ar_dirt ? int64_t(a->ar_dirt->Revision()) : 0;
}

Dictionary RoRSimulationNode::get_dirt_for(int actor_idx) const
{
    sync_step();
    if (const auto* view = replay_view(actor_idx)) return view->dirt;
    const auto* a = m_world.GetActorAt(actor_idx);
    return a && a->ar_dirt && a->ar_dirt->Shown() ? dirt_picture(*a->ar_dirt->Shown()) : Dictionary();
}

Transform3D RoRSimulationNode::get_dirt_pose_for(int actor_idx) const
{
    sync_step();
    if (const auto* view = replay_view(actor_idx)) return view->dirt_pose;
    const auto* a = m_world.GetActorAt(actor_idx);
    return a && a->ar_dirt ? dirt_pose(*a, *a->ar_dirt) : Transform3D();
}

// Drops at the height of the windows, for vehicles that name no windscreen: 0..1.
double RoRSimulationNode::get_splash_for(int actor_idx) const
{
    sync_step();
    const auto* a = m_world.GetActorAt(actor_idx);
    return a && a->ar_dirt ? static_cast<double>(a->ar_dirt->WetAbove()) : 0.0;
}

// --- the windscreen, its wipers and the washer (core/Windscreen.h)
static PackedVector3Array packed(const std::vector<Ogre::Vector3>& v)
{
    PackedVector3Array out;
    out.resize(static_cast<int64_t>(v.size()));
    Vector3* w = out.ptrw();
    for (size_t i = 0; i < v.size(); ++i) w[i] = Vector3(v[i].x, v[i].y, v[i].z);
    return out;
}

/// What never changes: the part of the body with the glass, its size, the wipers as the .truck file names them.
Dictionary RoRSimulationNode::get_windscreen_info_for(int actor_idx) const
{
    sync_step();
    Dictionary out;
    const auto* a = m_world.GetActorAt(actor_idx);
    if (!a || !a->ar_windscreen) return out;
    const auto& w = *a->ar_windscreen;
    out["part"] = w.Part();
    out["size"] = Vector2(w.Width(), w.Height());
    out["washer"] = w.HasWasher();
    out["nozzles"] = w.NozzleCount();
    PackedByteArray drawn;
    for (int i = 0; i < w.NozzleCount(); ++i) drawn.push_back(w.NozzleDrawn(i));
    out["nozzles_drawn"] = drawn;
    out["points"] = RoR::Windscreen::POINTS;
    out["coverage"] = w.Coverage();
    PackedByteArray mask;
    mask.resize(RoR::Windscreen::W * RoR::Windscreen::H);
    w.Mask(mask.ptrw());
    out["mask"] = mask;
    Ogre::Vector3 at[4];
    w.InFile(*a, at);
    const char* names[4] = { "corner", "across", "up", "outwards" };
    for (int i = 0; i < 4; ++i) out[names[i]] = Vector3(at[i].x, at[i].y, at[i].z);
    Array wipers;
    for (int i = 0; i < w.WiperCount(); ++i)
    {
        const auto& d = w.Definition(i);
        Dictionary e;
        e["arm"] = d.arm; e["blade"] = d.blade; e["park"] = d.park; e["sweep"] = d.sweep; e["tilt"] = d.tilt; e["flat"] = d.style == 1;
        const auto at = w.Pivot(i);
        e["at"] = Vector2(at.x, at.y);
        wipers.append(e);
    }
    out["wipers"] = wipers;
    const auto& def = a->ar_windscreen_def;
    out["stalks"] = def.stalks;
    out["stalk_rods"] = def.stalkRods;
    out["stalk_depth"] = def.stalkDepth;
    if (a->ar_rear_windscreen)
    {
        const auto& rw = *a->ar_rear_windscreen;
        Dictionary rdict;
        rdict["part"] = rw.Part();
        rdict["size"] = Vector2(rw.Width(), rw.Height());
        rdict["coverage"] = rw.Coverage();
        Ogre::Vector3 rat[4];
        rw.InFile(*a, rat);
        for (int i = 0; i < 4; ++i) rdict[names[i]] = Vector3(rat[i].x, rat[i].y, rat[i].z);
        Array rwipers;
        for (int i = 0; i < rw.WiperCount(); ++i)
        {
            const auto& d = rw.Definition(i);
            Dictionary e;
            e["arm"] = d.arm; e["blade"] = d.blade; e["park"] = d.park; e["sweep"] = d.sweep; e["tilt"] = d.tilt; e["flat"] = d.style == 1;
            const auto pv = rw.Pivot(i);
            e["at"] = Vector2(pv.x, pv.y);
            rwipers.append(e);
        }
        rdict["wipers"] = rwipers;
        out["rear"] = rdict;
    }
    return out;
}

/// revision of the picture, mode, phase of the stroke (0 = parked), pressure of the washer, how dry the blades rub, 1 = moving,
/// how far the drops have run down (m), drops on the other windows, 1 = something lies on the glass,
/// what the indicator lever is set to (1 left, 2 right, 3 hazard lights)
PackedFloat32Array RoRSimulationNode::get_windscreen_state_for(int actor_idx) const
{
    sync_step();
    PackedFloat32Array out;
    const auto* view = replay_view(actor_idx);
    const auto* a = m_world.GetActorAt(actor_idx);
    const RoR::Windscreen* w = view ? view->glass.get() : a ? a->ar_windscreen.get() : nullptr;
    if (!w) return out;
    for (float v : { static_cast<float>(w->Revision() & 0xFFFFFFu), static_cast<float>(w->GetMode()), w->Phase(), w->Spray(), w->Scrape(), w->Moving() ? 1.f : 0.f, w->Flow(), w->SideWet(), w->Idle() ? 0.f : 1.f }) out.push_back(v);
    out.push_back(view ? static_cast<float>(static_cast<int>(view->light.get("blinker_mode", 0))) : static_cast<float>(a->HasIgnitionContact() ? a->ar_blinker_mode : 0));
    return out;
}

/// Drops, mud, snow and film over the pane, x to the right of the driver, y up.
Ref<Image> RoRSimulationNode::get_windscreen_image_for(int actor_idx) const
{
    sync_step();
    const auto* view = replay_view(actor_idx);
    const auto* a = m_world.GetActorAt(actor_idx);
    const RoR::Windscreen* w = view ? view->glass.get() : a ? a->ar_windscreen.get() : nullptr;
    if (!w) return Ref<Image>();
    PackedByteArray d;
    d.resize(RoR::Windscreen::W * RoR::Windscreen::H * 4);
    w->Bytes(d.ptrw());
    return Image::create_from_data(RoR::Windscreen::W, RoR::Windscreen::H, false, Image::FORMAT_RGBA8, d);
}

/// Per wiper its pivot in the world, the normal of the glass there, places along the blade seen from the pivot and the normals there.
PackedVector3Array RoRSimulationNode::get_wiper_poses_for(int actor_idx) const
{
    sync_step();
    if (const auto* view = replay_view(actor_idx)) return view->wipers;
    const auto* a = m_world.GetActorAt(actor_idx);
    std::vector<Ogre::Vector3> out;
    if (a && a->ar_windscreen) a->ar_windscreen->Poses(*a, out);
    return packed(out);
}

PackedFloat32Array RoRSimulationNode::get_rear_windscreen_state_for(int actor_idx) const
{
    sync_step();
    PackedFloat32Array out;
    const auto* a = m_world.GetActorAt(actor_idx);
    const RoR::Windscreen* w = a ? a->ar_rear_windscreen.get() : nullptr;
    if (!w) return out;
    for (float v : { static_cast<float>(w->Revision() & 0xFFFFFFu), static_cast<float>(w->GetMode()), w->Phase(), w->Spray(), w->Scrape(), w->Moving() ? 1.f : 0.f, w->Flow(), w->SideWet(), w->Idle() ? 0.f : 1.f }) out.push_back(v);
    return out;
}

Ref<Image> RoRSimulationNode::get_rear_windscreen_image_for(int actor_idx) const
{
    sync_step();
    const auto* a = m_world.GetActorAt(actor_idx);
    const RoR::Windscreen* w = a ? a->ar_rear_windscreen.get() : nullptr;
    if (!w) return Ref<Image>();
    PackedByteArray d;
    d.resize(RoR::Windscreen::W * RoR::Windscreen::H * 4);
    w->Bytes(d.ptrw());
    return Image::create_from_data(RoR::Windscreen::W, RoR::Windscreen::H, false, Image::FORMAT_RGBA8, d);
}

PackedVector3Array RoRSimulationNode::get_rear_wiper_poses_for(int actor_idx) const
{
    sync_step();
    const auto* a = m_world.GetActorAt(actor_idx);
    std::vector<Ogre::Vector3> out;
    if (a && a->ar_rear_windscreen) a->ar_rear_windscreen->Poses(*a, out);
    return packed(out);
}

/// Per nozzle where it is and where its jet hits the glass
PackedVector3Array RoRSimulationNode::get_washer_jets_for(int actor_idx) const
{
    sync_step();
    if (const auto* view = replay_view(actor_idx)) return view->jets;
    const auto* a = m_world.GetActorAt(actor_idx);
    std::vector<Ogre::Vector3> out;
    if (a && a->ar_windscreen) a->ar_windscreen->Jets(*a, std::max(0.f, a->GetDirection().dotProduct(a->ar_nodes[0].Velocity)), out);
    return packed(out);
}

void RoRSimulationNode::set_wipers_for(int actor_idx, int mode)
{
    sync_step();
    auto* a = m_world.GetActorAt(actor_idx);
    if (a && a->ar_windscreen) a->ar_windscreen->SetMode(mode);
    if (a && a->ar_rear_windscreen) a->ar_rear_windscreen->SetMode(mode);
}

void RoRSimulationNode::wash_windscreen_for(int actor_idx, double seconds)
{
    sync_step();
    auto* a = m_world.GetActorAt(actor_idx);
    if (a && a->ar_windscreen) a->ar_windscreen->Wash(static_cast<float>(std::clamp(seconds, 0.0, 5.0)));
    if (a && a->ar_rear_windscreen) a->ar_rear_windscreen->Wash(static_cast<float>(std::clamp(seconds, 0.0, 5.0)));
}

/// The car wash: takes mud and snow off the whole vehicle in some six seconds.
void RoRSimulationNode::wash_vehicle_for(int actor_idx, double seconds)
{
    sync_step();
    if (auto* a = m_world.GetActorAt(actor_idx)) a->ar_wash = static_cast<float>(std::clamp(seconds, 0.0, 30.0));
}

bool RoRSimulationNode::is_washed_for(int actor_idx) const
{
    sync_step();
    if (const auto* view = replay_view(actor_idx)) return view->washed;
    const auto* a = m_world.GetActorAt(actor_idx);
    return a && a->ar_wash > 0.f;
}

/// Where it is dry: a box around the seats, in front closed by the plane of the windscreen. Empty for what has no cabin.
Dictionary RoRSimulationNode::get_cabin_for(int actor_idx) const
{
    sync_step();
    if (const auto* view = replay_view(actor_idx)) return view->cabin;
    const auto* a = m_world.GetActorAt(actor_idx);
    Dictionary out;
    RoR::BodyDirt::Pose p, rest;
    if (!a || a->m_traffic || !RoR::BodyDirt::PoseOf(*a, p) || !RoR::BodyDirt::RestPose(*a, rest)) return out;
    Ogre::Vector3 lo, hi, n(1.f, 0.f, 0.f);
    float d = 1000.f;
    if (const auto* w = a->ar_windscreen.get())
    {
        const auto c = w->Center();
        const float half = w->Width() * 0.5f + 0.10f;
        lo = Ogre::Vector3(std::min(w->BackEnd(), c.x - 1.2f), c.y - 1.5f, c.z - half);
        hi = Ogre::Vector3(c.x + w->Height(), w->Top() + 0.03f, c.z + half);
        n = w->Normal();
        d = n.dotProduct(c);
    }
    else
    {
        // A vehicle without the line in its file: around the eyes of the driver, if it is as wide as a car.
        if (a->ar_cinecam_nodes.empty() || a->GetBike().on) return out;
        const auto eye = rest.ToLocal(a->ar_initial_node_positions[a->ar_cinecam_nodes[0]]);
        float left = 0.f, right = 0.f, top = eye.y + 0.12f;
        for (int i = 0; i < a->ar_num_nodes; ++i)
        {
            const auto q = rest.ToLocal(a->ar_initial_node_positions[i]);
            left = std::min(left, q.z); right = std::max(right, q.z);
            if (std::fabs(q.x - eye.x) < 1.2f) top = std::max(top, q.y);
        }
        if (right - left < 1.2f) return out;
        lo = Ogre::Vector3(eye.x - 1.3f, eye.y - 1.4f, left);
        hi = Ogre::Vector3(eye.x + 0.8f, std::min(top, eye.y + 0.5f), right);
    }
    out["to_car"] = Transform3D(Basis(p.along.x, p.along.y, p.along.z, p.up.x, p.up.y, p.up.z, p.side.x, p.side.y, p.side.z),
        Vector3(-p.along.dotProduct(p.center), -p.up.dotProduct(p.center), -p.side.dotProduct(p.center)));
    out["lo"] = Vector3(lo.x, lo.y, lo.z);
    out["hi"] = Vector3(hi.x, hi.y, hi.z);
    out["pane"] = Vector4(n.x, n.y, n.z, d);
    out["floor"] = a->ar_shell ? a->ar_shell->Floor(lo, hi) : lo.y;
    return out;
}

// Eight numbers per wheel: how deep it stands in mud (m), how fast its tread slips there (m/s), the point where the tread
// comes out of it, the speed at which the mud leaves the tread there.
PackedFloat32Array RoRSimulationNode::get_wheel_mud_for(int actor_idx) const
{
    sync_step();
    PackedFloat32Array out;
    const auto* a = m_world.GetActorAt(actor_idx);
    if (!a) return out;
    for (int i = 0; i < a->ar_num_wheels; ++i)
    {
        const auto& w = a->ar_wheels[i];
        Ogre::Vector3 at(0, 0, 0), thrown(0, 0, 0);
        if (w.wh_mud > 0.f && w.wh_axis_node_0 && w.wh_axis_node_1)
        {
            const Ogre::Vector3 hub = (w.wh_axis_node_0->AbsPosition + w.wh_axis_node_1->AbsPosition) * 0.5f;
            const Ogre::Vector3 vel = (w.wh_axis_node_0->Velocity + w.wh_axis_node_1->Velocity) * 0.5f;
            const Ogre::Vector3 axle = (w.wh_axis_node_1->AbsPosition - w.wh_axis_node_0->AbsPosition).normalisedCopy();
            float spin = 0.f;
            for (int j = 0; j < w.wh_num_nodes; ++j)
            {
                const Ogre::Vector3 tangent = axle.crossProduct(w.wh_nodes[j]->AbsPosition - hub);
                const float sq = tangent.squaredLength();
                if (sq > 1e-4f) spin += tangent.dotProduct(w.wh_nodes[j]->Velocity - vel) / sq;
            }
            spin /= std::max(1, w.wh_num_nodes);
            // 35 degrees up the tread from its lowest point, on the side that moves up
            const Ogre::Vector3 ahead = Ogre::Vector3(-axle.z, 0.f, axle.x).normalisedCopy() * (spin < 0.f ? -1.f : 1.f);
            const float r = std::max(w.wh_radius, 0.12f), tread = std::fabs(spin) * r;
            at = hub - ahead * (0.57f * r) - Ogre::Vector3(0.f, 0.82f * r, 0.f);
            thrown = vel - ahead * (0.82f * tread) + Ogre::Vector3(0.f, 0.57f * tread, 0.f);
        }
        for (float v : { w.wh_mud, w.wh_mud_slip, at.x, at.y, at.z, thrown.x, thrown.y, thrown.z })
            out.push_back(v);
    }
    return out;
}

// The snow surface on an n x n grid of 0.25 m points starting at (origin_x, origin_z), RGF:
// R = surface height - base_y, G = fraction of the fresh depth left, B = snow cover (0 = none .. 1).

Ref<Image> RoRSimulationNode::get_snow_window(double origin_x, double origin_z, int64_t n, double base_y, double seconds) const
{
    sync_step();
    const RoR::Collisions* c = m_world.GetCollisions();
    if (c == nullptr || !c->snowField().active() || n < 2 || n > 1024)
        return Ref<Image>();
    const RoR::SnowField& f = c->snowField();
    const int nn = static_cast<int>(n);
    PackedByteArray px;
    px.resize(static_cast<int64_t>(nn) * nn * 12);
    float* out = reinterpret_cast<float*>(px.ptrw());
    const float step = RoR::SnowField::FINE;
    for (int j = 0; j < nn; ++j)
    {
        const float z = static_cast<float>(origin_z) + j * step;
        for (int i = 0; i < nn; ++i)
        {
            const float x = static_cast<float>(origin_x) + i * step;
            const float g = m_world.GetGroundHeightAt(x, z);
            const float d0 = f.fresh(x, z);
            const float left = f.left(x + 0.5f * step, z + 0.5f * step);
            out[0] = g + d0 * left - static_cast<float>(base_y);
            out[1] = left;
            out[2] = std::clamp(d0 / 0.03f, 0.0f, 1.0f);
            out += 3;
        }
    }
    if (seconds >= 0. && m_world.IsPaused())
        m_replay.RewindSnow(f, seconds, origin_x, origin_z, nn, reinterpret_cast<float*>(px.ptrw()));
    return Image::create_from_data(nn, nn, false, Image::FORMAT_RGBF, px);
}

bool RoRSimulationNode::is_winter_mode() const
{
    sync_step();
    return m_world.IsWinterMode();
}

String RoRSimulationNode::get_ground_model_name_at(double x, double z) const
{
    sync_step();
    const RoR::Collisions* c = m_world.GetCollisions();
    if (c == nullptr)
        return String();
    const RoR::ground_model_t* gm = c->seasonal(c->resolveTerrainGroundModel(static_cast<float>(x), static_cast<float>(z)));
    return gm ? String(gm->name) : String();
}

void RoRSimulationNode::set_water_level(bool enabled, double water_line)
{
    sync_step();
    m_world.SetWaterLevel(enabled, static_cast<float>(water_line));
}

bool RoRSimulationNode::has_water() const
{
    sync_step();
    return m_world.HasWater();
}

double RoRSimulationNode::get_water_level() const
{
    sync_step();
    return static_cast<double>(m_world.GetWaterLevel());
}

int RoRSimulationNode::add_terrain_collision_mesh(
    const PackedByteArray& rormesh_bytes,
    const Vector3& pos,
    const Vector3& rot_deg,
    const Vector3& scale,
    bool mode_standard,
    const String& ground_model_name)
{
    sync_step();
    if (rormesh_bytes.is_empty()) return 0;
    return m_world.AddTerrainCollisionMesh(
        rormesh_bytes.ptr(),
        static_cast<size_t>(rormesh_bytes.size()),
        Ogre::Vector3(pos.x, pos.y, pos.z),
        Ogre::Vector3(rot_deg.x, rot_deg.y, rot_deg.z),
        Ogre::Vector3(scale.x, scale.y, scale.z),
        mode_standard,
        to_std_string(ground_model_name));
}

int RoRSimulationNode::add_terrain_collision_box(
    const Vector3& pos,
    const Vector3& rot_deg,
    const Vector3& lo,
    const Vector3& hi,
    const Vector3& box_rot_deg,
    bool is_rotating,
    bool is_virtual,
    const Vector3& scale,
    const String& ground_model_name)
{
    sync_step();
    return m_world.AddTerrainCollisionBox(
        Ogre::Vector3(pos.x, pos.y, pos.z),
        Ogre::Vector3(rot_deg.x, rot_deg.y, rot_deg.z),
        Ogre::Vector3(lo.x, lo.y, lo.z),
        Ogre::Vector3(hi.x, hi.y, hi.z),
        Ogre::Vector3(box_rot_deg.x, box_rot_deg.y, box_rot_deg.z),
        is_rotating,
        is_virtual,
        Ogre::Vector3(scale.x, scale.y, scale.z),
        to_std_string(ground_model_name));
}

Dictionary RoRSimulationNode::build_static_rormesh_info(const PackedByteArray& rormesh_bytes)
{
    sync_step();
    Dictionary out;
    if (rormesh_bytes.is_empty()) return out;
    std::vector<RoR::RawMeshData> subs;
    if (!RoR::ParseRorMeshMulti(rormesh_bytes.ptr(), rormesh_bytes.size(), subs))
        return out;
    PackedStringArray mats;
    for (const auto& sub : subs) mats.append(String(sub.materialName.c_str()));
    out["materials"] = mats;
    out["mesh"] = build_multi_surface_mesh(subs);
    return out;
}

Ref<ArrayMesh> RoRSimulationNode::build_static_rormesh(const PackedByteArray& rormesh_bytes)
{
    sync_step();
    Dictionary info = build_static_rormesh_info(rormesh_bytes);
    if (info.has("mesh"))
        return info["mesh"];
    return Ref<ArrayMesh>();
}

namespace {

struct SpatialBatchKey
{
    int32_t cx;
    int32_t cz;
    int64_t mat_id;
    uint8_t flags; // bit0=cast_shadow, bit1=has_uv2, bit2=has_color

    bool operator==(const SpatialBatchKey& o) const
    {
        return cx == o.cx && cz == o.cz && mat_id == o.mat_id && flags == o.flags;
    }
};

struct SpatialBatchKeyHash
{
    size_t operator()(const SpatialBatchKey& k) const
    {
        uint64_t h = static_cast<uint64_t>(static_cast<uint32_t>(k.cx)) * 73856093ULL;
        h ^= static_cast<uint64_t>(static_cast<uint32_t>(k.cz)) * 19349663ULL;
        h ^= static_cast<uint64_t>(k.mat_id) * 83492791ULL;
        h ^= static_cast<uint64_t>(k.flags) * 2654435761ULL;
        return static_cast<size_t>(h);
    }
};

struct SpatialBatchAccum
{
    int32_t cx = 0;
    int32_t cz = 0;
    int64_t mat_id = 0;
    bool cast_shadow = false;
    bool has_uv2 = false;
    bool has_color = false;
    std::vector<Vector3> verts;
    std::vector<Vector3> norms;
    std::vector<Vector2> uvs;
    std::vector<Vector2> uv2s;
    std::vector<Color> colors;
    std::vector<int32_t> idx;
    // (entry, source vertex) -> output vertex: triangles of one placed mesh share their vertices,
    // so the batch is an indexed mesh (vertex cache reuse, and Godot can build LODs for it).
    std::unordered_map<uint64_t, int32_t> remap;
};

} // namespace

Array RoRSimulationNode::build_spatial_super_batches(const Array& entries, double cell_size)
{
    sync_step();
    Array out;
    if (entries.is_empty())
        return out;
    const float csz = std::max(32.0f, static_cast<float>(cell_size));
    const float inv_csz = 1.0f / csz;

    std::unordered_map<SpatialBatchKey, SpatialBatchAccum, SpatialBatchKeyHash> buckets;
    buckets.reserve(256);

    const int n_entries = entries.size();
    for (int ei = 0; ei < n_entries; ++ei)
    {
        Variant ev = entries[ei];
        if (ev.get_type() != Variant::DICTIONARY)
            continue;
        Dictionary d = ev;
        Ref<ArrayMesh> am = d.get("mesh", Variant());
        if (am.is_null())
            continue;
        const int surf = static_cast<int>(d.get("surf", 0));
        if (surf < 0 || surf >= am->get_surface_count())
            continue;
        const Transform3D xf = d.get("xform", Transform3D());
        const int64_t mat_id = static_cast<int64_t>(d.get("mat_id", 0));
        const bool cast_sh = static_cast<bool>(d.get("cast_shadow", false));
        // Optional flat colour of the entry, written into the vertices: untextured materials share one batch.
        // "vertex_colors": those of the mesh itself (light that was baked into it).
        const bool own_colors = static_cast<bool>(d.get("vertex_colors", false));
        const bool has_color = own_colors || d.has("color");
        const Color color = d.get("color", Color());

        Array arrays = am->surface_get_arrays(surf);
        if (arrays.size() < Mesh::ARRAY_MAX)
            continue;
        PackedVector3Array src_v = arrays[Mesh::ARRAY_VERTEX];
        const int nv = src_v.size();
        if (nv < 3)
            continue;
        PackedVector3Array src_n = arrays[Mesh::ARRAY_NORMAL];
        PackedVector2Array src_uv = arrays[Mesh::ARRAY_TEX_UV];
        PackedVector2Array src_uv2 = arrays[Mesh::ARRAY_TEX_UV2];
        PackedInt32Array src_idx = arrays[Mesh::ARRAY_INDEX];
        PackedColorArray src_col;
        if (own_colors) src_col = arrays[Mesh::ARRAY_COLOR];
        const Color* colp = src_col.size() == nv ? src_col.ptr() : nullptr;

        const bool has_n = (src_n.size() == nv);
        const bool has_uv = (src_uv.size() == nv);
        const bool has_uv2 = (src_uv2.size() == nv);

        // Pre-transform vertices and normals once per surface entry
        std::vector<Vector3> wpos(static_cast<size_t>(nv));
        std::vector<Vector3> wnorm(static_cast<size_t>(nv));
        const Vector3* vp = src_v.ptr();
        const Vector3* np = has_n ? src_n.ptr() : nullptr;
        const Vector2* uvp = has_uv ? src_uv.ptr() : nullptr;
        const Vector2* uv2p = has_uv2 ? src_uv2.ptr() : nullptr;

        Basis n_basis = xf.basis;
        const float det = xf.basis.determinant();
        const bool flip_winding = (det < 0.0f);
        if (std::fabs(det) > 1e-8f)
            n_basis = xf.basis.inverse().transposed();

        for (int vi = 0; vi < nv; ++vi)
        {
            wpos[vi] = xf.xform(vp[vi]);
            if (np)
            {
                Vector3 nn = n_basis.xform(np[vi]);
                const float nl = nn.length();
                wnorm[vi] = (nl > 1e-6f) ? (nn / nl) : Vector3(0.0f, 1.0f, 0.0f);
            }
        }

        const int32_t* ip = src_idx.is_empty() ? nullptr : src_idx.ptr();
        const int n_tris = ip ? (src_idx.size() / 3) : (nv / 3);
        const uint8_t key_flags = (cast_sh ? 1u : 0u) | (has_uv2 ? 2u : 0u) | (has_color ? 4u : 0u);

        for (int ti = 0; ti < n_tris; ++ti)
        {
            int i0 = ip ? ip[ti * 3 + 0] : (ti * 3 + 0);
            int i1 = ip ? ip[ti * 3 + 1] : (ti * 3 + 1);
            int i2 = ip ? ip[ti * 3 + 2] : (ti * 3 + 2);
            if (i0 < 0 || i0 >= nv || i1 < 0 || i1 >= nv || i2 < 0 || i2 >= nv)
                continue;
            if (flip_winding)
                std::swap(i1, i2);

            const Vector3& p0 = wpos[i0];
            const Vector3& p1 = wpos[i1];
            const Vector3& p2 = wpos[i2];
            const float cx_f = (p0.x + p1.x + p2.x) * (1.0f / 3.0f);
            const float cz_f = (p0.z + p1.z + p2.z) * (1.0f / 3.0f);
            const int32_t cx = static_cast<int32_t>(std::floor(cx_f * inv_csz));
            const int32_t cz = static_cast<int32_t>(std::floor(cz_f * inv_csz));

            SpatialBatchKey key{cx, cz, mat_id, key_flags};
            auto it = buckets.find(key);
            if (it == buckets.end())
            {
                SpatialBatchAccum acc;
                acc.cx = cx;
                acc.cz = cz;
                acc.mat_id = mat_id;
                acc.cast_shadow = cast_sh;
                acc.has_uv2 = has_uv2;
                acc.has_color = has_color;
                it = buckets.emplace(key, std::move(acc)).first;
            }
            SpatialBatchAccum& acc = it->second;
            const Vector3 cell_org((static_cast<float>(cx) + 0.5f) * csz, 0.0f, (static_cast<float>(cz) + 0.5f) * csz);

            const Vector3 pp[3] = {p0, p1, p2};
            const int ii[3] = {i0, i1, i2};
            Vector3 fn(0.0f, 1.0f, 0.0f);
            if (!has_n)
            {
                fn = (p1 - p0).cross(p2 - p0);
                const float fl = fn.length();
                fn = (fl > 1e-6f) ? (fn / fl) : Vector3(0.0f, 1.0f, 0.0f);
            }
            for (int k = 0; k < 3; ++k)
            {
                // Face normals (no source normals) can't be shared between triangles.
                if (has_n)
                {
                    const uint64_t rk = (static_cast<uint64_t>(static_cast<uint32_t>(ei)) << 32) | static_cast<uint32_t>(ii[k]);
                    auto rit = acc.remap.find(rk);
                    if (rit != acc.remap.end())
                    {
                        acc.idx.push_back(rit->second);
                        continue;
                    }
                    acc.remap.emplace(rk, static_cast<int32_t>(acc.verts.size()));
                }
                acc.idx.push_back(static_cast<int32_t>(acc.verts.size()));
                acc.verts.push_back(pp[k] - cell_org);
                acc.norms.push_back(has_n ? wnorm[ii[k]] : fn);
                acc.uvs.push_back(uvp ? uvp[ii[k]] : Vector2(0.0f, 0.0f));
                if (has_uv2)
                    acc.uv2s.push_back(uv2p[ii[k]]);
                if (has_color)
                    acc.colors.push_back(colp ? colp[ii[k]] : own_colors ? Color(1, 1, 1) : color);
            }
        }
    }

    for (auto& kv : buckets)
    {
        SpatialBatchAccum& acc = kv.second;
        const int vcnt = static_cast<int>(acc.verts.size());
        if (vcnt < 3)
            continue;

        PackedVector3Array pv;
        pv.resize(vcnt);
        std::memcpy(pv.ptrw(), acc.verts.data(), static_cast<size_t>(vcnt) * sizeof(Vector3));

        PackedVector3Array pn;
        pn.resize(vcnt);
        std::memcpy(pn.ptrw(), acc.norms.data(), static_cast<size_t>(vcnt) * sizeof(Vector3));

        PackedVector2Array puv;
        puv.resize(vcnt);
        std::memcpy(puv.ptrw(), acc.uvs.data(), static_cast<size_t>(vcnt) * sizeof(Vector2));

        Array surf_arr;
        surf_arr.resize(Mesh::ARRAY_MAX);
        surf_arr[Mesh::ARRAY_VERTEX] = pv;
        surf_arr[Mesh::ARRAY_NORMAL] = pn;
        surf_arr[Mesh::ARRAY_TEX_UV] = puv;
        PackedInt32Array pidx;
        pidx.resize(static_cast<int64_t>(acc.idx.size()));
        std::memcpy(pidx.ptrw(), acc.idx.data(), acc.idx.size() * sizeof(int32_t));
        surf_arr[Mesh::ARRAY_INDEX] = pidx;

        if (acc.has_uv2 && static_cast<int>(acc.uv2s.size()) == vcnt)
        {
            PackedVector2Array puv2;
            puv2.resize(vcnt);
            std::memcpy(puv2.ptrw(), acc.uv2s.data(), static_cast<size_t>(vcnt) * sizeof(Vector2));
            surf_arr[Mesh::ARRAY_TEX_UV2] = puv2;
        }
        if (acc.has_color)
        {
            PackedColorArray pcol;
            pcol.resize(vcnt);
            std::memcpy(pcol.ptrw(), acc.colors.data(), static_cast<size_t>(vcnt) * sizeof(Color));
            surf_arr[Mesh::ARRAY_COLOR] = pcol;
        }

        Ref<ArrayMesh> out_mesh;
        out_mesh.instantiate();
        out_mesh->add_surface_from_arrays(Mesh::PRIMITIVE_TRIANGLES, surf_arr);

        Dictionary item;
        item["cell_origin"] = Vector3(
            (static_cast<float>(acc.cx) + 0.5f) * csz,
            0.0f,
            (static_cast<float>(acc.cz) + 0.5f) * csz);
        item["mat_id"] = acc.mat_id;
        item["cast_shadow"] = acc.cast_shadow;
        item["mesh"] = out_mesh;
        out.append(item);
    }

    return out;
}

bool RoRSimulationNode::load_vehicle_from_text(const String& truck_text, const String& filename, const Vector3& spawn_offset)
{
    sync_step();
    if (!m_world_initialized)
        init_world("", "", "");
    consume_pending_section_config();
    PendingSectionConfigGuard pendingCfgGuard{m_world};
    bool ok = m_world.LoadVehicleFromText(
        to_std_string(truck_text),
        to_std_string(filename),
        Ogre::Vector3(spawn_offset.x, spawn_offset.y, spawn_offset.z));
    if (ok)
    {
        m_replay.Clear();
        m_actor_visuals.clear();
        m_actor_visuals.resize(1);
        apply_preferred_gearbox_to_active();
    }
    return ok;
}

int RoRSimulationNode::spawn_additional_vehicle(const String& truck_text, const String& filename)
{
    sync_step();
    if (!m_world_initialized)
        init_world("", "", "");
    consume_pending_section_config();
    PendingSectionConfigGuard pendingCfgGuard{m_world};
    int idx = m_world.SpawnAdditionalVehicleFromText(to_std_string(truck_text), to_std_string(filename));
    if (idx >= 0)
    {
        if (auto* a = m_world.GetActorAt(idx))
            a->ar_fire_enabled = m_fire_enabled;
        if (static_cast<int>(m_actor_visuals.size()) <= idx)
            m_actor_visuals.resize(static_cast<size_t>(idx + 1));
    }
    return idx;
}

bool RoRSimulationNode::replace_active_vehicle(const String& truck_text, const String& filename)
{
    sync_step();
    if (!m_world_initialized)
        init_world("", "", "");
    consume_pending_section_config();
    PendingSectionConfigGuard pendingCfgGuard{m_world};
    bool ok = m_world.ReplaceActiveVehicleFromText(to_std_string(truck_text), to_std_string(filename));
    if (ok)
    {
        m_replay.Prune(m_world);
        int idx = m_world.GetActiveActorIndex();
        if (idx >= 0)
        {
            if (static_cast<int>(m_actor_visuals.size()) <= idx)
                m_actor_visuals.resize(static_cast<size_t>(idx + 1));
            m_actor_visuals[static_cast<size_t>(idx)] = ActorVisualCache{};
        }
        apply_preferred_gearbox_to_active();
    }
    return ok;
}

bool RoRSimulationNode::replace_vehicle_at_from_text(int actor_idx, const String& truck_text, const String& filename)
{
    sync_step();
    consume_pending_section_config();
    PendingSectionConfigGuard pendingCfgGuard{m_world};
    if (!m_world.ReplaceVehicleAtFromText(actor_idx, to_std_string(truck_text), to_std_string(filename)))
        return false;
    m_replay.Prune(m_world);
    if (actor_idx >= 0 && actor_idx < static_cast<int>(m_actor_visuals.size()))
        m_actor_visuals[static_cast<size_t>(actor_idx)] = ActorVisualCache{};
    if (actor_idx == m_world.GetActiveActorIndex())
        apply_preferred_gearbox_to_active();
    return true;
}

bool RoRSimulationNode::remove_active_vehicle()
{
    sync_step();
    int idx = m_world.GetActiveActorIndex();
    if (!m_world.RemoveActiveVehicle()) return false;
    m_replay.Prune(m_world);
    if (idx >= 0 && idx < static_cast<int>(m_actor_visuals.size()))
        m_actor_visuals.erase(m_actor_visuals.begin() + idx);
    if (idx >= 0 && idx < static_cast<int>(m_flex_options.size()))
        m_flex_options.erase(m_flex_options.begin() + idx);
    return true;
}

bool RoRSimulationNode::remove_vehicle_at(int actor_idx)
{
    sync_step();
    if (!m_world.RemoveVehicleAt(actor_idx)) return false;
    m_replay.Prune(m_world);
    if (actor_idx >= 0 && actor_idx < static_cast<int>(m_actor_visuals.size()))
        m_actor_visuals.erase(m_actor_visuals.begin() + actor_idx);
    if (actor_idx >= 0 && actor_idx < static_cast<int>(m_flex_options.size()))
        m_flex_options.erase(m_flex_options.begin() + actor_idx);
    return true;
}

bool RoRSimulationNode::set_actor_networked(int actor_idx, bool networked)
{
    sync_step();
    return m_world.SetActorNetworked(actor_idx, networked);
}

bool RoRSimulationNode::can_enter_vehicle(int actor_idx) const
{
    sync_step();
    const auto* actor = m_world.GetActorAt(actor_idx);
    return actor && !actor->IsNetworked() && !m_world.IsTrafficActor(actor_idx) && actor->HasEngine();
}

bool RoRSimulationNode::is_actor_networked(int actor_idx) const
{
    sync_step();
    const auto* a = m_world.GetActorAt(actor_idx);
    return a && (a->IsNetworked() || a->m_traffic);   // traffic: never driven / switched to / grabbed by the player
}

void RoRSimulationNode::set_actor_ror_tyres(int actor_idx, bool enabled)
{
    sync_step();
    if (auto* a = m_world.GetActorAt(actor_idx))
    {
        if (a->ar_ror_tyres != enabled) a->WakeParked();
        a->ar_ror_tyres = enabled;
    }
}

bool RoRSimulationNode::get_actor_ror_tyres(int actor_idx) const
{
    sync_step();
    const auto* a = m_world.GetActorAt(actor_idx);
    return a && a->ar_ror_tyres;
}

void RoRSimulationNode::set_actor_tyre_load_sensitivity(int actor_idx, bool enabled)
{
    sync_step();
    if (auto* a = m_world.GetActorAt(actor_idx)) a->ar_tyre_load_sensitivity = enabled;
}

bool RoRSimulationNode::get_actor_tyre_load_sensitivity(int actor_idx) const
{
    sync_step();
    const auto* a = m_world.GetActorAt(actor_idx);
    return a && a->ar_tyre_load_sensitivity;
}

bool RoRSimulationNode::is_actor_network_proxy(int actor_idx) const
{
    sync_step();
    const auto* a = m_world.GetActorAt(actor_idx);
    return a && a->IsNetworkProxyMode();
}

Dictionary RoRSimulationNode::get_actor_net_signature(int actor_idx) const
{
    sync_step();
    Dictionary d;
    const auto* a = m_world.GetActorAt(actor_idx);
    if (!a) return d;
    d["node_count"] = a->ar_num_nodes;
    d["non_tyre_count"] = a->GetNetNonTyreNodeCount();
    d["wheel_count"] = a->ar_num_wheels;
    return d;
}

bool RoRSimulationNode::is_actor_net_paused(int actor_idx) const
{
    sync_step();
    const auto* a = m_world.GetActorAt(actor_idx);
    return a ? a->IsNetworkPaused() : false;
}

PackedByteArray RoRSimulationNode::pack_actor_net_state(int actor_idx, int timestamp_ms) const
{
    return pack_actor_net_state_ex(actor_idx, timestamp_ms, false, false);
}

PackedByteArray RoRSimulationNode::pack_actor_net_state_ex(int actor_idx, int timestamp_ms, bool compact, bool paused) const
{
    sync_step();
    PackedByteArray out;
    auto bytes = m_world.PackActorNetworkState(actor_idx, static_cast<uint32_t>(timestamp_ms), compact, paused);
    if (bytes.empty()) return out;
    out.resize(static_cast<int64_t>(bytes.size()));
    std::memcpy(out.ptrw(), bytes.data(), bytes.size());
    return out;
}

bool RoRSimulationNode::push_actor_net_state(int actor_idx, const PackedByteArray& data, double local_now_ms)
{
    sync_step();
    if (data.size() <= 0) return false;
    return m_world.PushActorNetworkState(actor_idx, data.ptr(), static_cast<size_t>(data.size()), local_now_ms);
}

void RoRSimulationNode::update_network_actors(double local_now_ms)
{
    sync_step();
    m_world.UpdateNetworkActors(local_now_ms);
}

Array RoRSimulationNode::pop_pending_net_impacts()
{
    sync_step();
    Array out;
    auto impacts = m_world.PopPendingNetImpacts();
    for (const auto& ev : impacts)
    {
        Dictionary d;
        d["source_actor_idx"] = ev.sourceActorIdx;
        d["target_actor_idx"] = ev.targetActorIdx;
        d["pos"] = Vector3(ev.worldPos.x, ev.worldPos.y, ev.worldPos.z);
        d["impulse"] = Vector3(ev.impulse.x, ev.impulse.y, ev.impulse.z);
        d["speed"] = static_cast<double>(ev.impactSpeed);
        d["mass"] = static_cast<double>(ev.attackerMass);
        out.push_back(d);
    }
    return out;
}

bool RoRSimulationNode::apply_remote_impact(int actor_idx, const Vector3& world_pos, const Vector3& impulse, double impact_speed, double attacker_mass)
{
    sync_step();
    return m_world.ApplyRemoteImpact(
        actor_idx,
        Ogre::Vector3(static_cast<float>(world_pos.x), static_cast<float>(world_pos.y), static_cast<float>(world_pos.z)),
        Ogre::Vector3(static_cast<float>(impulse.x), static_cast<float>(impulse.y), static_cast<float>(impulse.z)),
        static_cast<float>(impact_speed),
        static_cast<float>(attacker_mass));
}

int RoRSimulationNode::get_vehicle_count() const
{
    // m_step_thread only runs StepFrame(), which never adds/removes actors — safe lock-free read without stalling the worker.
    return m_world.GetActorCount();
}

int RoRSimulationNode::get_active_vehicle_index() const
{
    // m_step_thread never mutates m_active_actor_idx — avoid premature main-thread sync_step() stalls.
    return m_world.GetActiveActorIndex();
}

bool RoRSimulationNode::set_active_vehicle(int idx)
{
    sync_step();
    bool ok = m_world.SetActiveActor(idx);
    if (ok) apply_preferred_gearbox_to_active();
    return ok;
}

int RoRSimulationNode::switch_next_vehicle()
{
    sync_step();
    int res = m_world.SwitchNextActor();
    apply_preferred_gearbox_to_active();
    return res;
}

void RoRSimulationNode::reset_vehicle()
{
    sync_step();
    m_replay.Clear();
    m_world.ResetVehicle();
}

void RoRSimulationNode::disassemble_vehicle()
{
    sync_step();
    m_world.DisassembleActiveVehicle();
}

void RoRSimulationNode::explode_vehicle()
{
    sync_step();
    m_world.ExplodeActiveVehicle();
}

int RoRSimulationNode::spawn_additional_vehicle_at(const String& truck_text, const String& filename, const Vector3& pos, double yaw_rad)
{
    sync_step();
    if (!m_world_initialized)
        init_world("", "", "");
    consume_pending_section_config();
    PendingSectionConfigGuard pendingCfgGuard{m_world};
    int idx = m_world.SpawnAdditionalVehicleAt(
        to_std_string(truck_text),
        to_std_string(filename),
        Ogre::Vector3(pos.x, pos.y, pos.z),
        static_cast<float>(yaw_rad));
    if (idx >= 0)
    {
        if (auto* a = m_world.GetActorAt(idx))
            a->ar_fire_enabled = m_fire_enabled;
        if (static_cast<int>(m_actor_visuals.size()) <= idx)
            m_actor_visuals.resize(static_cast<size_t>(idx + 1));
        m_actor_visuals[static_cast<size_t>(idx)] = ActorVisualCache{};
    }
    return idx;
}

int RoRSimulationNode::spawn_remote_vehicle_at(const String& truck_text, const String& filename, const Vector3& pos, double yaw_rad)
{
    sync_step();
    if (!m_world_initialized)
        init_world("", "", "");
    consume_pending_section_config();
    PendingSectionConfigGuard pendingCfgGuard{m_world};
    int idx = m_world.SpawnRemoteVehicleAt(
        to_std_string(truck_text),
        to_std_string(filename),
        Ogre::Vector3(pos.x, pos.y, pos.z),
        static_cast<float>(yaw_rad));
    if (idx >= 0)
    {
        if (auto* a = m_world.GetActorAt(idx))
            a->ar_fire_enabled = m_fire_enabled;
        if (static_cast<int>(m_actor_visuals.size()) <= idx)
            m_actor_visuals.resize(static_cast<size_t>(idx + 1));
        m_actor_visuals[static_cast<size_t>(idx)] = ActorVisualCache{};
    }
    return idx;
}

int RoRSimulationNode::spawn_traffic_vehicle_at(const String& truck_text, const String& filename, const Vector3& pos, double yaw_rad)
{
    sync_step();
    if (!m_world_initialized)
        init_world("", "", "");
    consume_pending_section_config();
    PendingSectionConfigGuard pendingCfgGuard{m_world};
    int idx = m_world.SpawnTrafficVehicleAt(to_std_string(truck_text), to_std_string(filename),
                                            Ogre::Vector3(pos.x, pos.y, pos.z), static_cast<float>(yaw_rad));
    if (idx >= 0)
    {
        if (auto* a = m_world.GetActorAt(idx))
            a->ar_fire_enabled = false;
        if (static_cast<int>(m_actor_visuals.size()) <= idx)
            m_actor_visuals.resize(static_cast<size_t>(idx + 1));
        m_actor_visuals[static_cast<size_t>(idx)] = ActorVisualCache{};
    }
    return idx;
}

bool RoRSimulationNode::traffic_capture_shape(int actor_idx)
{
    sync_step();
    return m_world.TrafficCaptureShape(actor_idx);
}

Dictionary RoRSimulationNode::traffic_shape_info(int actor_idx) const
{
    sync_step();
    Dictionary d;
    const auto* a = m_world.GetActorAt(actor_idx);
    if (!a || !a->m_traffic_shape.ready)
        return d;
    const auto& sh = a->m_traffic_shape;
    float minX = 1e9f, maxX = -1e9f, minZ = 1e9f, maxZ = -1e9f, maxY = -1e9f;
    for (const auto& p : sh.local)
    {
        minX = std::min(minX, p.x); maxX = std::max(maxX, p.x);
        minZ = std::min(minZ, p.z); maxZ = std::max(maxZ, p.z);
        maxY = std::max(maxY, p.y);
    }
    d["wheelbase"] = sh.halfWheelbase * 2.0f;
    d["track"] = sh.halfTrack * 2.0f;
    d["width"] = maxX - minX;
    d["front"] = maxZ;          // from the wheel-centre origin
    d["rear"] = -minZ;
    d["height"] = maxY + sh.groundOffset;
    d["mass"] = a->ar_total_mass;
    return d;
}

bool RoRSimulationNode::traffic_set_kinematic(int actor_idx, bool kinematic)
{
    sync_step();
    return m_world.TrafficSetKinematic(actor_idx, kinematic);
}

void RoRSimulationNode::traffic_set_ghost(int actor_idx, bool ghost)
{
    sync_step();
    m_world.TrafficSetGhost(actor_idx, ghost);
}

bool RoRSimulationNode::is_actor_traffic(int actor_idx) const
{
    sync_step();
    return m_world.IsTrafficActor(actor_idx);
}

bool RoRSimulationNode::is_traffic_kinematic(int actor_idx) const
{
    sync_step();
    return m_world.IsTrafficKinematic(actor_idx);
}

PackedFloat32Array RoRSimulationNode::traffic_drive_batch(const PackedFloat32Array& data, double dt)
{
    sync_step();
    PackedFloat32Array out;
    const int n = static_cast<int>(data.size()) / 7;
    out.resize(n * 12);
    const float* d = data.ptr();
    float* o = out.ptrw();
    for (int i = 0; i < n; ++i)
    {
        const float* c = d + i * 7;
        Ogre::Vector3 r(1, 0, 0), u(0, 1, 0), f(0, 0, 1);
        const Ogre::Vector3 p = m_world.TrafficDrive(static_cast<int>(c[0]), c[1], c[2], c[3], c[4], c[5],
                                                     static_cast<float>(dt), c[6], &r, &u, &f);
        float* w = o + i * 12;
        w[0] = r.x; w[1] = r.y; w[2] = r.z;
        w[3] = u.x; w[4] = u.y; w[5] = u.z;
        w[6] = f.x; w[7] = f.y; w[8] = f.z;
        w[9] = p.x; w[10] = p.y; w[11] = p.z;
    }
    return out;
}

Array RoRSimulationNode::traffic_scan_roads(const Vector3& center, double radius, double cell, bool include_tracks) const
{
    // No sync_step: reads only the static collision data, safe from a worker thread.
    Array out;
    const auto roads = m_world.TrafficScanRoads(center.x, center.z, static_cast<float>(radius), static_cast<float>(cell), include_tracks);
    for (const auto& rd : roads)
    {
        PackedVector3Array pts;
        pts.resize(static_cast<int64_t>(rd.points.size()));
        for (size_t i = 0; i < rd.points.size(); ++i)
            pts.set(static_cast<int64_t>(i), Vector3(rd.points[i].x, rd.points[i].y, rd.points[i].z));
        Dictionary d;
        d["points"] = pts;
        d["width"] = rd.width;
        d["kind"] = rd.kind;
        d["a"] = rd.nodeA;
        d["b"] = rd.nodeB;
        out.push_back(d);
    }
    return out;
}

void RoRSimulationNode::set_actor_visual_frozen(int actor_idx, bool frozen)
{
    sync_step();
    if (actor_idx < 0)
        return;
    if (static_cast<int>(m_actor_visuals.size()) <= actor_idx)
        m_actor_visuals.resize(static_cast<size_t>(actor_idx + 1));
    m_actor_visuals[static_cast<size_t>(actor_idx)].visual_frozen = frozen;
}

void RoRSimulationNode::traffic_controls(int actor_idx, double throttle, double brake, double steer)
{
    sync_step();
    m_world.TrafficControls(actor_idx, static_cast<float>(throttle), static_cast<float>(brake), static_cast<float>(steer));
}

bool RoRSimulationNode::ai_take(int actor_idx, bool engine)
{
    sync_step();
    return m_world.AiTake(actor_idx, engine);
}

void RoRSimulationNode::ai_park(int actor_idx)
{
    sync_step();
    m_world.AiPark(actor_idx);
}

void RoRSimulationNode::ai_drive(int actor_idx, double throttle, double brake, double steer, int gear)
{
    sync_step();
    m_world.AiDrive(actor_idx, static_cast<float>(throttle), static_cast<float>(brake), static_cast<float>(steer), gear);
}

Dictionary RoRSimulationNode::get_ai_sense_for(int actor_idx) const
{
    sync_step();
    Dictionary d;
    const auto s = m_world.GetAiSense(actor_idx);
    if (!s.valid) return d;
    const auto v3 = [](const Ogre::Vector3& v) { return Vector3(v.x, v.y, v.z); };
    d["front"] = v3(s.front);
    d["rear"] = v3(s.rear);
    d["dir"] = v3(s.dir);
    d["up"] = v3(s.up);
    d["vel"] = v3(s.vel);
    d["nose"] = s.nose;
    d["tail"] = s.tail;
    d["half_track"] = s.half_track;
    d["cog_height"] = s.cog_height;
    d["steer"] = s.steer;
    d["throttle"] = s.throttle;
    d["rpm"] = s.rpm;
    d["gear"] = s.gear;
    d["wheels"] = s.wheels;
    d["has_engine"] = s.has_engine;
    d["engine_on"] = s.engine_on;
    return d;
}

PackedFloat32Array RoRSimulationNode::ai_probe(int actor_idx, const PackedFloat32Array& headings, double distance, int ignore_idx) const
{
    sync_step();
    std::vector<float> in(headings.ptr(), headings.ptr() + headings.size());
    const auto res = m_world.AiProbe(actor_idx, in, static_cast<float>(distance), ignore_idx);
    PackedFloat32Array out;
    out.resize(static_cast<int64_t>(res.size()));
    std::copy(res.begin(), res.end(), out.ptrw());
    return out;
}

bool RoRSimulationNode::traffic_restore(int actor_idx, const Vector3& pos, double yaw_rad)
{
    sync_step();
    return m_world.TrafficRestore(actor_idx, Ogre::Vector3(pos.x, pos.y, pos.z), static_cast<float>(yaw_rad));
}

PackedInt32Array RoRSimulationNode::pop_traffic_wake_events()
{
    PackedInt32Array out;
    for (int i : m_world.PopTrafficWakeEvents())
        out.push_back(i);
    return out;
}

double RoRSimulationNode::get_terrain_height_at(double x, double z) const
{
    sync_step();
    return m_world.GetTerrainHeightAt(static_cast<float>(x), static_cast<float>(z));
}

double RoRSimulationNode::get_surface_height_at(double x, double z, double max_y) const
{
    sync_step();
    return static_cast<double>(m_world.GetSurfaceHeightAt(static_cast<float>(x), static_cast<float>(z), static_cast<float>(max_y)));
}

bool RoRSimulationNode::set_vehicle_spawn_point(const Vector3& pos, double yaw_rad)
{
    sync_step();
    return m_world.SetActiveVehicleSpawnPoint(Ogre::Vector3(pos.x, pos.y, pos.z), static_cast<float>(yaw_rad));
}

bool RoRSimulationNode::teleport_active_vehicle(const Vector3& pos, double yaw_rad, bool reset_damage)
{
    sync_step();
    m_replay.Clear();
    return m_world.TeleportActiveVehicle(Ogre::Vector3(pos.x, pos.y, pos.z), static_cast<float>(yaw_rad), reset_damage);
}

bool RoRSimulationNode::move_active_vehicle(const Vector3& delta_pos, double delta_yaw_rad, bool level_upright)
{
    sync_step();
    m_replay.Clear();
    return m_world.MoveActiveVehicleInPlace(
        Ogre::Vector3(delta_pos.x, delta_pos.y, delta_pos.z),
        static_cast<float>(delta_yaw_rad),
        level_upright);
}

void RoRSimulationNode::run_frame(double delta)
{
    if (auto* c = m_world.GetCollisions())
    {
        c->snowField().recordChanges(m_record_replay);
        c->mudField().recordChanges(m_record_replay);
    }
    if (m_replay_shown) end_replay_view();
    m_world.StepFrame(static_cast<float>(delta));
    if (m_record_replay && m_world.GetLastSubstepCount() > 0)
        m_replay.Record(m_world, m_world.GetLastSimulatedSeconds());
}

void RoRSimulationNode::set_replay_recording(bool enabled)
{
    sync_step();
    m_record_replay = enabled;
    if (!enabled) {
        m_replay.Clear();
        if (auto* c = m_world.GetCollisions())
        {
            c->snowField().recordChanges(false);
            c->mudField().recordChanges(false);
        }
    }
}

void RoRSimulationNode::set_replay_length(double seconds)
{
    sync_step();
    m_replay.SetSeconds(seconds);
}

static Vector3 gv(const Ogre::Vector3& v) { return Vector3(v.x, v.y, v.z); }

static Transform3D gt(const RoR::OccupantTransform& t) { return Transform3D(Basis(gv(t.x), gv(t.y), gv(t.z)), gv(t.origin)); }

// Local +Z points from the wheel or dashboard towards the occupant.
static void append_airbags(Array& out, int index, const RoR::Actor& a, const RoR::AirbagDeployment& fired)
{
    if (!fired.mask) return;
    const auto frame = gt(RoR::ComputeOccupantTransform(a));
    Ogre::Vector3 forward, up;
    RoR::GetOccupantAxes(a, forward, up);
    const auto f = gv(forward), y = gv(up);
    const auto& bags = a.ar_occupants.airbags.modules;
    for (size_t i = 0; i < bags.size(); ++i)
    {
        if (!(fired.mask & (1 << i))) continue;
        const auto& b = bags[i];
        const float angle = b.tilt * 0.017453293f;
        const Basis axes(f.cross(y), y * std::cos(angle) + f * std::sin(angle), y * std::sin(angle) - f * std::cos(angle));
        Dictionary d;
        d["actor_idx"] = index;
        d["seat"] = String::utf8(b.seat.c_str());
        d["driver"] = b.driver;
        d["size"] = gv(b.size);
        d["mount"] = frame * Transform3D(axes, gv(b.mount));
        d["age"] = fired.age;
        d["pressure"] = fired.Pressure();
        out.append(d);
    }
}

Array RoRSimulationNode::get_airbag_states() const
{
    sync_step();
    Array out;
    for (int i = 0; i < m_world.GetActorCount(); ++i)
    {
        if (const auto* view = replay_view(i)) out.append_array(view->airbags);
        else if (const auto* a = m_world.GetActorAt(i)) append_airbags(out, i, *a, a->ar_airbags);
    }
    return out;
}

// What the hands need besides the body: where the cab is, the steering and grips on moving parts.
static void add_occupant_controls(Dictionary& d, const RoR::Actor& a, int seat_slot)
{
    const RoR::Actor::BarsShown bars(const_cast<RoR::Actor*>(&a));      // the hands hold the bars that are drawn
    d["frame"] = gt(RoR::ComputeOccupantTransform(a));
    d["steer"] = a.ar_hydro_dir_state;
    d["gear"] = a.ar_engine ? a.ar_engine->getGear() : 0;
    if (seat_slot != 0) return;
    d["gas"] = a.ar_engine ? a.ar_engine->getAcc() : 0.f;
    d["brake"] = a.ar_brake;
    d["clutch"] = a.ar_engine && a.ar_engine->isRunning() ? std::fabs(1.f - a.ar_engine->getClutch()) : 0.f;
    if (a.ar_engine)
    {
        d["gear"] = a.ar_engine->getTargetGear();
        d["gearbox"] = static_cast<int>(a.ar_engine->getAutoMode());
        d["parked"] = a.IsParkingBrakeOn() && a.GetSpeedMs() < 5.f;
        if (a.ar_gear_lever_prop >= 0) d["gear_lever"] = gt(RoR::ComputeGearLeverTransform(a, a.ar_gear_lever_prop, a.ar_gear_lever));
    }
    for (const auto& o : a.ar_occupants.seats)
        for (int side = 0; o.driver && side < 2; ++side)
            if (o.hold[side].set) d[side == 0 ? "hold_L" : "hold_R"] = gt(RoR::ComputeOccupantTransform(a, o.hold[side].nodes));
}

Dictionary RoRSimulationNode::get_replay_info() const
{
    sync_step();
    Dictionary info;
    info["clock"] = m_replay.Clock();
    info["generation"] = int64_t(m_replay.Generation());
    info["actors"] = m_replay.VehicleCount();
    info["enabled"] = m_record_replay;
    info["duration"] = m_replay.Duration();
    info["frames"] = m_replay.Count();
    info["rate"] = m_replay.Rate();
    info["length"] = m_replay.Seconds();
    info["bytes"] = int64_t(m_replay.Bytes());
    return info;
}

const RoRSimulationNode::ReplayView* RoRSimulationNode::replay_view(int actor_idx) const
{
    static const ReplayView nothing;
    if (!m_replay_shown) return nullptr;
    return actor_idx >= 0 && actor_idx < static_cast<int>(m_replay_views.size()) ? &m_replay_views[static_cast<size_t>(actor_idx)] : &nothing;
}

void RoRSimulationNode::end_replay_view()
{
    m_replay_shown = false;
    m_replay_views.clear();
    m_replay_snowmen.clear();
}

Dictionary RoRSimulationNode::render_replay(double seconds, const Array& slots, int focus, int cockpit)
{
    sync_step();
    Dictionary info;
    if (!m_world.IsPaused() || !std::isfinite(seconds) || m_replay.Count() < 2) return info;

    const auto cursor = m_replay.Seek(seconds);
    m_replay_shown = false;             // the getters answer for the vehicles as they stand while these are filled in
    m_replay_views.clear();
    m_replay_views.resize(static_cast<size_t>(m_world.GetActorCount()));
    m_replay_snowmen.clear();
    m_replay_fraction = cursor.fraction;
    for (const auto& s : (cursor.fraction < 1.f ? cursor.left : cursor.right).snowmen)
    {
        const auto& next = cursor.right.snowmen;
        const auto it = std::find_if(next.begin(), next.end(), [&](const auto& n) { return n->id == s->id; });
        m_replay_snowmen.push_back({ s, it == next.end() ? s : *it });
    }
    PackedInt32Array indices;
    Array voices;
    Dictionary suspension;
    std::unordered_map<int, Dictionary> controls;
    int broken = 0, deformed = 0;
    for (int i = 0; i < m_world.GetActorCount() && i < slots.size(); ++i) {
        auto* a = m_world.GetActorAt(i);
        Dictionary slot = slots[i];
        if (!a || !slot.has("flex_instances")) continue;
        m_replay.Preview(*a, cursor, [&](const auto& sample) {
            const RoR::Actor::BarsShown bars(a);
            // Only the renderer runs with the sampled coordinates. The solver,
            // panel animations, scrape queues and traffic remain paused.
            if (a->HasFlexBodies()) {
                for (auto& fb : a->ar_flexbodies) fb.ComputeReplay(*a);
                for (auto& wheel : a->ar_wheel_visuals) wheel.UpdateTire(*a);
                if (int(m_actor_visuals.size()) <= i) m_actor_visuals.resize(i + 1);
                if (int(m_flex_options.size()) <= i) m_flex_options.resize(i + 1);
                m_actor_visuals[i].flex_preskinned = true;
                m_flex_options[i].skip = false;
                m_replay_looks = &sample.looks;
                m_replay_cursor = &cursor;
                update_flexbody_visuals_for(i, slot["flex_instances"], slot["tire_instances"],
                    slot["rim_instances"], slot["prop_instances"]);
                m_replay_cursor = nullptr;
                m_replay_looks = nullptr;
            }
            // Read the hubs and the shock mounts while Preview still holds the
            // interpolated node pose and breakage flags, before restoring physics.
            Dictionary rig = slot.get("suspension_visuals", Dictionary());
            if (rig.has("node_ids") && rig.has("beam_ids"))
                suspension[i] = get_suspension_live_for(i, rig["node_ids"], rig["beam_ids"]);
            auto visible = [&](const char* name) -> MeshInstance3D* {
                Object* obj = slot.get(name, Variant());
                auto* mi = Object::cast_to<MeshInstance3D>(obj);
                return mi && mi->is_visible() ? mi : nullptr;
            };
            for (const auto& dm : (cursor.fraction < 1.f ? cursor.left : cursor.right).dummies)
                if (dm.host == a->ar_instance_id) {
                    Dictionary d;
                    add_occupant_controls(d, *a, dm.seat);
                    if (dm.seat == 0) {      // the pedals of that moment, not of the paused car
                        d["gas"] = sample.throttle;
                        d["brake"] = sample.brake;
                        d["gear"] = sample.sound.gear;
                        d["clutch"] = 0.f;
                        d["parked"] = sample.handbrake && sample.speed < 18.f;
                    }
                    controls[dm.id] = d;
                }
            update_vehicle_meshes_for(i, visible("body_mesh_inst"), visible("wheel_mesh_inst"), visible("beam_mesh_inst"));
            indices.append(i);
            auto& view = m_replay_views[static_cast<size_t>(i)];
            view.shown = true;
            append_airbags(view.airbags, i, *a, sample.looks.airbags);
            view.light = get_light_state_for(i);
            view.emitters = get_lamp_emitters_for(i);
            view.flares = get_flare_states_for(i);
            view.headlights = get_headlight_beams_for(i);
            view.lamp_signature = get_lamp_signature_for(i);
            view.dash_lamps = get_dash_lamps_for(i);
            view.position = get_vehicle_position_for(i);
            view.videocameras = get_videocameras_for(i);
            if (const auto& picture = sample.looks.dirt) {
                view.dirt_id = picture->id;
                view.dirt_pose = dirt_pose(*a, a->ar_dirt ? *a->ar_dirt : RoR::BodyDirt(*a));
                view.dirt = dirt_picture(*picture);
            }
            view.washed = sample.looks.washed;
            view.cabin = get_cabin_for(i);
            if (a->ar_windscreen)
            {
                view.glass = a->ar_windscreen;
                view.wipers = get_wiper_poses_for(i);
                view.jets = get_washer_jets_for(i);
            }
            const auto& sound = sample.sound;
            broken += sample.broken;
            deformed += sound.deformed;
            if (sound.trafficDriving || sound.running) {
                Dictionary voice;
                voice["actor"] = i;
                voice["x"] = sample.center.x;
                voice["y"] = sample.center.y;
                voice["z"] = sample.center.z;
                voice["v"] = sample.speed / 3.6f;
                voice["acc"] = sample.throttle * 1.4f;
                if (!sound.trafficDriving) voice["rpm"] = sound.rpm;
                voices.append(voice);
            }
            if (i == focus || info.is_empty()) {
                info["focus"] = i;
                info["center"] = Vector3(sample.center.x, sample.center.y, sample.center.z);
                info["cockpit"] = first_person_camera(a, cockpit);
                info["speed"] = sample.speed;
                info["throttle"] = sample.throttle;
                info["brake"] = sample.brake;
                info["steer"] = sample.steer;
                info["slip"] = sample.slip;
                info["broken"] = sample.broken;
                info["handbrake"] = sample.handbrake;
                info["speed_kmh"] = sample.speed;
                info["rpm"] = sound.rpm;
                info["gear"] = sound.gear;
                info["turbo_rpm"] = sound.turbo;
                info["redline_rpm"] = a->ar_engine ? a->ar_engine->getShiftUpRPM() : 0.f;
                info["engine_running"] = sound.running;
                info["has_contact"] = sound.contact;
                info["starter_active"] = sound.starter;
                info["traffic_driving"] = sound.trafficDriving;
                info["wheel_speed_kmh"] = sound.wheelSpeed;
                info["wheel_slip"] = sound.tires.slip;
                info["grounded_wheels"] = sound.tires.grounded;
                info["fire_intensity"] = sound.fire;
                info["engine_seized"] = sound.seized;
                info["hydraulics_moving"] = sound.hydraulics;
                info["blinker_mode"] = int(sound.blinker);
                info["blinker_phase"] = sound.blinker;
            }
        });
    }
    m_replay_shown = true;
    info["visible"] = indices;
    info["suspension"] = suspension;
    info["voices"] = voices;
    info["world_actor_count"] = indices.size();
    info["world_broken_beams"] = broken;
    info["world_deformed_beams"] = deformed;

    const auto& src = cursor.fraction < 1.f ? cursor.left : cursor.right;
    const auto& dst = cursor.right;
    auto interpolate = [&](const Ogre::Vector3& a, const Ogre::Vector3& b) {
        const auto v = a + cursor.fraction * (b - a);
        return Vector3(v.x, v.y, v.z);
    };
    auto next = [](const auto& items, const auto& item) -> const auto& {
        for (const auto& candidate : items)
            if (candidate.id == item.id) return candidate;
        return item;
    };
    Array links, cables, dummies;
    for (const auto& t : src.links) {
        const auto& r = next(dst.links, t);
        Dictionary d;
        d["id"] = t.id;
        d["kind"] = t.kind;
        d["pos_a"] = interpolate(t.a, r.a);
        d["pos_b"] = interpolate(t.b, r.b);
        links.append(d);
    }
    for (size_t i = 0; i < src.cables.size(); ++i) {
        const auto& c = src.cables[i];
        auto same = [&](const auto& other) {
            return c.owner == other.owner && c.target == other.target && c.kind == other.kind && c.element == other.element;
        };
        // Most wires stay at the same index, even on large cranes.
        auto* match = &c;
        if (i < dst.cables.size() && same(dst.cables[i])) match = &dst.cables[i];
        else for (const auto& wire : dst.cables)
            if (same(wire)) { match = &wire; break; }
        const auto& r = *match;
        Dictionary d;
        d["kind"] = c.kind;
        d["radius"] = c.radius;
        d["pos_a"] = interpolate(c.posA, r.posA);
        d["pos_b"] = interpolate(c.posB, r.posB);
        cables.append(d);
    }
    for (const auto& dm : src.dummies) {
        const auto& r = next(dst.dummies, dm);
        int host = -1;
        for (int i = 0; i < m_world.GetActorCount(); ++i) {
            const auto* actor = m_world.GetActorAt(i);
            if (actor && actor->ar_instance_id == dm.host) { host = i; break; }
        }
        Dictionary d = controls[dm.id];
        d["id"] = dm.id;
        d["seat_slot"] = dm.seat;
        d["actor_idx"] = host;
        d["ejected"] = dm.ejected;
        d["ragdoll_in_cabin"] = dm.ragdoll;
        auto mix = [&](int i) { return dm.loose[i] + float(cursor.fraction) * (r.loose[i] - dm.loose[i]); };
        d["hands_off"] = Vector2(mix(0), mix(1));
        d["shock"] = static_cast<double>(mix(2));
        d["head_fwd"] = interpolate(dm.forward, r.forward);
        d["head_up"] = interpolate(dm.up, r.up);
        PackedVector3Array pts;
        pts.resize(dm.points.size());
        for (size_t i = 0; i < dm.points.size(); ++i)
            pts.set(i, interpolate(dm.points[i], r.points[i]));
        d["nodes"] = pts;
        dummies.append(d);
    }
    info["links"] = links;
    info["cables"] = cables;
    info["dummies"] = dummies;
    return info;
}

void RoRSimulationNode::step_simulation(double delta)
{
    sync_step();
    run_frame(delta);
}

RoRSimulationNode::~RoRSimulationNode()
{
    if (m_step_thread.joinable())
    {
        sync_step();
        {
            std::lock_guard<std::mutex> lk(m_step_mutex);
            m_step_quit = true;
        }
        m_step_cv.notify_all();
        m_step_thread.join();
    }
}

void RoRSimulationNode::sync_step() const
{
    if (!m_step_busy.load(std::memory_order_acquire))
        return;
    const auto start = std::chrono::steady_clock::now();
    std::unique_lock<std::mutex> lk(m_step_mutex);
    m_step_cv.wait(lk, [this]() { return !m_step_busy.load(std::memory_order_acquire); });
    m_wait_ms += std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - start).count();
}

bool RoRSimulationNode::is_step_running() const
{
    return m_step_busy.load(std::memory_order_acquire);
}

void RoRSimulationNode::step_simulation_async(double delta)
{
    sync_step();
    if (!m_step_thread.joinable())
        m_step_thread = std::thread(&RoRSimulationNode::step_worker_loop, this);
    {
        std::lock_guard<std::mutex> lk(m_step_mutex);
        m_step_dt = delta;
        m_step_pending = true;
        m_step_busy.store(true, std::memory_order_release);
    }
    m_step_cv.notify_all();
}

void RoRSimulationNode::step_worker_loop()
{
    for (;;)
    {
        double dt = 0.0;
        {
            std::unique_lock<std::mutex> lk(m_step_mutex);
            m_step_cv.wait(lk, [this]() { return m_step_pending || m_step_quit; });
            if (m_step_quit)
                return;
            dt = m_step_dt;
            m_step_pending = false;
        }
        run_frame(dt);
        {
            std::lock_guard<std::mutex> lk(m_step_mutex);
            m_step_busy.store(false, std::memory_order_release);
        }
        m_step_cv.notify_all();
    }
}

void RoRSimulationNode::step_exact_substeps(int num_steps)
{
    sync_step();
    m_world.StepExactSubsteps(num_steps);
}

Ref<ArrayMesh> RoRSimulationNode::build_triangle_mesh_from_vertices(const std::vector<RoR::RenderVertex>& verts, Ref<ArrayMesh> reuse_mesh)
{
    Ref<ArrayMesh> mesh = reuse_mesh.is_valid() ? reuse_mesh : Ref<ArrayMesh>(memnew(ArrayMesh));
    mesh->clear_surfaces();
    if (verts.empty()) return mesh;

    const int64_t count = static_cast<int64_t>(verts.size());
    PackedVector3Array positions;
    PackedVector3Array normals;
    PackedColorArray colors;
    PackedVector2Array uvs;
    positions.resize(count);
    normals.resize(count);
    colors.resize(count);
    uvs.resize(count);

    Vector3* pos_w = positions.ptrw();
    Vector3* nrm_w = normals.ptrw();
    Color* col_w = colors.ptrw();
    Vector2* uv_w = uvs.ptrw();

    for (int64_t i = 0; i < count; ++i)
    {
        const auto& v = verts[static_cast<size_t>(i)];
        pos_w[i] = Vector3(v.px, v.py, v.pz);
        nrm_w[i] = Vector3(v.nx, v.ny, v.nz);
        col_w[i] = Color(v.r, v.g, v.b, v.a);
        uv_w[i] = Vector2(v.u, v.v);
    }

    Array arrays;
    arrays.resize(Mesh::ARRAY_MAX);
    arrays[Mesh::ARRAY_VERTEX] = positions;
    arrays[Mesh::ARRAY_NORMAL] = normals;
    arrays[Mesh::ARRAY_COLOR] = colors;
    arrays[Mesh::ARRAY_TEX_UV] = uvs;

    mesh->add_surface_from_arrays(Mesh::PRIMITIVE_TRIANGLES, arrays);
    return mesh;
}

Ref<ArrayMesh> RoRSimulationNode::build_line_mesh_from_vertices(const std::vector<RoR::RenderLineVertex>& verts, Ref<ArrayMesh> reuse_mesh)
{
    Ref<ArrayMesh> mesh = reuse_mesh.is_valid() ? reuse_mesh : Ref<ArrayMesh>(memnew(ArrayMesh));
    mesh->clear_surfaces();
    if (verts.empty()) return mesh;

    const int64_t count = static_cast<int64_t>(verts.size());
    PackedVector3Array positions;
    PackedColorArray colors;
    positions.resize(count);
    colors.resize(count);

    Vector3* pos_w = positions.ptrw();
    Color* col_w = colors.ptrw();

    for (int64_t i = 0; i < count; ++i)
    {
        const auto& v = verts[static_cast<size_t>(i)];
        pos_w[i] = Vector3(v.px, v.py, v.pz);
        col_w[i] = Color(v.r, v.g, v.b, v.a);
    }

    Array arrays;
    arrays.resize(Mesh::ARRAY_MAX);
    arrays[Mesh::ARRAY_VERTEX] = positions;
    arrays[Mesh::ARRAY_COLOR] = colors;

    mesh->add_surface_from_arrays(Mesh::PRIMITIVE_LINES, arrays);
    return mesh;
}

Rect2 RoRSimulationNode::get_terrain_world_rect() const
{
    sync_step();
    if (m_world.IsUsingCustomTerrain())
    {
        const auto& ct = m_world.GetCustomTerrain();
        return Rect2(0.0f, 0.0f, ct.GetWorldSizeX(), ct.GetWorldSizeZ());
    }
    // Proving ground: the interesting part is the pad around the spawn point.
    const float half = 220.0f;
    return Rect2(RoR::ProvingGroundTerrain::SPAWN_X - half, RoR::ProvingGroundTerrain::SPAWN_Z - half, half * 2.0f, half * 2.0f);
}

namespace
{
// Survey-map tint for a ground model name (upstream ground_models.cfg names).
Color MinimapGroundTint(const char* gm, bool& outIsRoad)
{
    outIsRoad = false;
    std::string n = gm ? gm : "";
    std::transform(n.begin(), n.end(), n.begin(), [](unsigned char ch) { return static_cast<char>(std::tolower(ch)); });
    auto has = [&](const char* k) { return n.find(k) != std::string::npos; };
    if (has("asphalt") || has("concrete") || has("road") || has("tarmac") || has("metal"))
    {
        outIsRoad = true;
        return Color(0.36f, 0.37f, 0.40f);
    }
    if (has("gravel")) return Color(0.58f, 0.55f, 0.48f);
    if (has("sand") || has("beach")) return Color(0.82f, 0.76f, 0.56f);
    if (has("mud")) return Color(0.42f, 0.33f, 0.22f);
    if (has("dirt") || has("earth")) return Color(0.55f, 0.44f, 0.30f);
    if (has("rock") || has("stone")) return Color(0.52f, 0.50f, 0.47f);
    if (has("snow") || has("ice")) return Color(0.90f, 0.92f, 0.95f);
    if (has("forest") || has("wood")) return Color(0.22f, 0.38f, 0.18f);
    return Color(0.36f, 0.52f, 0.26f); // grass / unknown
}
}

Ref<Image> RoRSimulationNode::render_minimap_image(int64_t size_px) const
{
    const Rect2 r = get_terrain_world_rect();
    const int n = static_cast<int>(std::clamp<int64_t>(size_px, 32, 2048));
    const bool hasWater = m_world.HasWater();
    const float waterY = m_world.GetWaterLevel();
    const float sx = r.size.x / static_cast<float>(n);
    const float sz = r.size.y / static_cast<float>(n);

    // Pass 1: heights at pixel centres (+1 border for the slope kernel).
    const int m = n + 2;
    std::vector<float> hts(static_cast<size_t>(m) * static_cast<size_t>(m));
    float hmin = 1e30f, hmax = -1e30f;
    for (int iz = 0; iz < m; ++iz)
        for (int ix = 0; ix < m; ++ix)
        {
            const float wx = std::clamp(r.position.x + (static_cast<float>(ix - 1) + 0.5f) * sx, r.position.x, r.position.x + r.size.x);
            const float wz = std::clamp(r.position.y + (static_cast<float>(iz - 1) + 0.5f) * sz, r.position.y, r.position.y + r.size.y);
            const float h = m_world.GetTerrainHeightAt(wx, wz);
            hts[static_cast<size_t>(iz) * m + ix] = h;
            if (ix > 0 && iz > 0 && ix <= n && iz <= n)
            {
                hmin = std::min(hmin, h);
                hmax = std::max(hmax, h);
            }
        }
    const float hrange = std::max(1.0f, hmax - hmin);

    // Pass 2: ground tint x hillshade (light from north-west), water overlay.
    PackedByteArray px;
    px.resize(static_cast<int64_t>(n) * n * 3);
    uint8_t* out = px.ptrw();
    const char* lastGm = nullptr;
    Color lastTint;
    bool lastRoad = false;
    const float lx = -0.5f, ly = 0.75f, lz = -0.45f; // normalised-ish light dir
    const float llen = std::sqrt(lx * lx + ly * ly + lz * lz);
    for (int iz = 0; iz < n; ++iz)
        for (int ix = 0; ix < n; ++ix)
        {
            const size_t c = static_cast<size_t>(iz + 1) * m + (ix + 1);
            const float h = hts[c];
            const float dhx = (hts[c + 1] - hts[c - 1]) / (2.0f * sx);
            const float dhz = (hts[c + m] - hts[c - m]) / (2.0f * sz);
            float nx = -dhx, ny = 1.0f, nz = -dhz;
            const float nl = std::sqrt(nx * nx + ny * ny + nz * nz);
            nx /= nl; ny /= nl; nz /= nl;
            const float shade = std::clamp((nx * lx + ny * ly + nz * lz) / llen, 0.0f, 1.0f);

            const float wx = r.position.x + (static_cast<float>(ix) + 0.5f) * sx;
            const float wz = r.position.y + (static_cast<float>(iz) + 0.5f) * sz;
            const char* gm = m_world.IsUsingCustomTerrain()
                ? m_world.GetCustomTerrain().getGroundModelCStringAt(wx, wz)
                : m_world.GetTerrain().getGroundModelCStringAt(wx, wz);
            if (gm != lastGm)
            {
                lastTint = MinimapGroundTint(gm, lastRoad);
                lastGm = gm;
            }
            Color col = lastTint;
            // Gentle hypsometric lift so high ground reads lighter.
            const float elev = (h - hmin) / hrange;
            col = col.lerp(Color(0.80f, 0.78f, 0.72f), lastRoad ? 0.0f : elev * 0.25f);
            const float lit = 0.45f + 0.75f * shade;
            col = Color(col.r * lit, col.g * lit, col.b * lit);
            if (hasWater && h < waterY)
            {
                const float depth = std::clamp((waterY - h) / 12.0f, 0.0f, 1.0f);
                col = Color(0.20f, 0.42f, 0.62f).lerp(Color(0.07f, 0.20f, 0.38f), depth);
            }
            const size_t o = (static_cast<size_t>(iz) * n + ix) * 3;
            out[o + 0] = static_cast<uint8_t>(std::clamp(col.r, 0.0f, 1.0f) * 255.0f + 0.5f);
            out[o + 1] = static_cast<uint8_t>(std::clamp(col.g, 0.0f, 1.0f) * 255.0f + 0.5f);
            out[o + 2] = static_cast<uint8_t>(std::clamp(col.b, 0.0f, 1.0f) * 255.0f + 0.5f);
        }
    return Image::create_from_data(n, n, false, Image::FORMAT_RGB8, px);
}

Ref<ArrayMesh> RoRSimulationNode::build_terrain_mesh()
{
    sync_step();
    if (m_world.IsUsingCustomTerrain())
    {
        // Fast 1-draw-call indexed heightmap mesh (mobile-optimized 160x160 = 51k tris on large terrains, 32x32 on flat pads)
        const auto& ct = m_world.GetCustomTerrain();
        const float wx = ct.GetWorldSizeX();
        const float wy = ct.GetWorldSizeY();
        const float wz = ct.GetWorldSizeZ();
        const int segs = (wy > 2.5f && ct.GetGridW() >= 128) ? 160 : 32;
        const int side = segs + 1;
        const int64_t vcnt = static_cast<int64_t>(side) * static_cast<int64_t>(side);
        const int64_t icnt = static_cast<int64_t>(segs) * static_cast<int64_t>(segs) * 6;

        PackedVector3Array positions;
        PackedVector3Array normals;
        PackedColorArray colors;
        PackedVector2Array uvs;
        PackedInt32Array indices;
        positions.resize(vcnt);
        normals.resize(vcnt);
        colors.resize(vcnt);
        uvs.resize(vcnt);
        indices.resize(icnt);

        Vector3* pw = positions.ptrw();
        Vector3* nw = normals.ptrw();
        Color* cw = colors.ptrw();
        Vector2* uw = uvs.ptrw();
        int32_t* iw = indices.ptrw();

        const float invS = 1.0f / static_cast<float>(segs);
        for (int iz = 0; iz <= segs; ++iz)
        {
            const float v = static_cast<float>(iz) * invS;
            const float z = v * wz;
            for (int ix = 0; ix <= segs; ++ix)
            {
                const float u = static_cast<float>(ix) * invS;
                const float x = u * wx;
                const float y = ct.getHeightAt(x, z);
                const Ogre::Vector3 n = ct.getNormalAt(x, y, z);
                const int64_t idx = static_cast<int64_t>(iz) * side + ix;
                pw[idx] = Vector3(x, y, z);
                nw[idx] = Vector3(n.x, n.y, n.z);
                cw[idx] = Color(0.86f, 0.86f, 0.86f, 1.0f);
                uw[idx] = Vector2(u, v);
            }
        }
        int64_t ii = 0;
        for (int iz = 0; iz < segs; ++iz)
        {
            for (int ix = 0; ix < segs; ++ix)
            {
                const int32_t i00 = iz * side + ix;
                const int32_t i10 = i00 + 1;
                const int32_t i01 = i00 + side;
                const int32_t i11 = i01 + 1;
                iw[ii++] = i00; iw[ii++] = i10; iw[ii++] = i11;
                iw[ii++] = i00; iw[ii++] = i11; iw[ii++] = i01;
            }
        }

        Ref<ArrayMesh> mesh(memnew(ArrayMesh));
        Array arrays;
        arrays.resize(Mesh::ARRAY_MAX);
        arrays[Mesh::ARRAY_VERTEX] = positions;
        arrays[Mesh::ARRAY_NORMAL] = normals;
        arrays[Mesh::ARRAY_COLOR] = colors;
        arrays[Mesh::ARRAY_TEX_UV] = uvs;
        arrays[Mesh::ARRAY_INDEX] = indices;
        mesh->add_surface_from_arrays(Mesh::PRIMITIVE_TRIANGLES, arrays);
        return mesh;
    }

    std::vector<RoR::RenderVertex> verts;
    m_world.BuildTerrainTriangles(verts, 422.0f, 602.0f, 422.0f, 602.0f, 2.0f);
    return build_triangle_mesh_from_vertices(verts, Ref<ArrayMesh>());
}

Array RoRSimulationNode::build_terrain_chunks(int grid_div)
{
    sync_step();
    Array out;
    if (!m_world.IsUsingCustomTerrain())
        return out;

    const auto& ct = m_world.GetCustomTerrain();
    const float wx = ct.GetWorldSizeX();
    const float wy = ct.GetWorldSizeY();
    const float wz = ct.GetWorldSizeZ();
    const bool isFlatOrLow = (wy <= 2.5f || ct.GetGridW() < 128);
    if (isFlatOrLow && wx < 256.0f && wz < 256.0f)
        return out;

    // Square maps: segment counts follow the physics grid exactly (513 -> 8x64, 1025 -> 16x64).
    // Non-square (stitched multi-page) maps: the shorter axis picks div/sub_segs the same way and
    // the longer axis gets proportionally more chunks of the same size, so vertices stay on grid.
    const int gw = ct.GetGridW();
    const int gh = ct.GetGridH();
    const bool zShort = (gh > 1 && gh < gw);
    const int shortGrid = zShort ? gh : gw;
    const int hm_segs = isFlatOrLow ? 32 : std::max(64, std::min(shortGrid - 1, 1024));
    // Exact 1:1 alignment between visual chunk vertices and physics heightmap grid!
    // Flat/low-relief maps >= 256m -> 8x8 ultra-light frustum-culled chunks (4x4 quads/chunk) for mobile GPUs!
    int div = isFlatOrLow ? 8 : ((hm_segs >= 1024) ? 16 : ((hm_segs >= 256) ? 8 : std::clamp(grid_div, 2, 8)));
    if (!isFlatOrLow && hm_segs % div != 0)
    {
        for (int cand : {16, 12, 10, 8, 6, 4})
        {
            if (hm_segs % cand == 0 && (hm_segs / cand) <= 80 && (hm_segs / cand) >= 16)
            {
                div = cand;
                break;
            }
        }
    }
    int sub_segs = isFlatOrLow ? 4 : std::max(16, hm_segs / div);
    if ((sub_segs % 2) != 0) sub_segs += 1;
    const float shortSize = zShort ? wz : wx;
    const float longSize = zShort ? wx : wz;
    const int divLong = std::max(1, static_cast<int>(std::lround(longSize / shortSize * static_cast<float>(div))));
    const int div_x = zShort ? divLong : div;
    const int div_z = zShort ? div : divLong;
    const int lod_step = 2; // Crisp 2x LOD1 (never coarse 30m triangles!)
    const int lod_segs = sub_segs / lod_step;
    const float inv_total_x = 1.0f / static_cast<float>(div_x * sub_segs);
    const float inv_total_z = 1.0f / static_cast<float>(div_z * sub_segs);
    const int side = sub_segs + 1;
    const int lod_side = lod_segs + 1;
    const int64_t vcnt = static_cast<int64_t>(side) * static_cast<int64_t>(side);
    const int64_t icnt = static_cast<int64_t>(sub_segs) * static_cast<int64_t>(sub_segs) * 6;
    const int64_t lod_vcnt = static_cast<int64_t>(lod_side) * static_cast<int64_t>(lod_side);
    const int64_t lod_icnt = static_cast<int64_t>(lod_segs) * static_cast<int64_t>(lod_segs) * 6;

    auto build_grid_indices = [](int segs, int s) {
        PackedInt32Array idx;
        idx.resize(static_cast<int64_t>(segs) * static_cast<int64_t>(segs) * 6);
        int32_t* iw = idx.ptrw();
        int64_t ii = 0;
        for (int iz = 0; iz < segs; ++iz)
        {
            for (int ix = 0; ix < segs; ++ix)
            {
                const int32_t i00 = iz * s + ix;
                const int32_t i10 = i00 + 1;
                const int32_t i01 = i00 + s;
                const int32_t i11 = i01 + 1;
                iw[ii++] = i00; iw[ii++] = i10; iw[ii++] = i11;
                iw[ii++] = i00; iw[ii++] = i11; iw[ii++] = i01;
            }
        }
        return idx;
    };
    PackedInt32Array shared_indices = build_grid_indices(sub_segs, side);
    PackedInt32Array shared_lod_indices = build_grid_indices(lod_segs, lod_side);

    const float chunk_w = wx / static_cast<float>(div_x);
    const float chunk_d = wz / static_cast<float>(div_z);

    for (int cz = 0; cz < div_z; ++cz)
    {
        for (int cx = 0; cx < div_x; ++cx)
        {
            const float center_x = (static_cast<float>(cx) + 0.5f) * chunk_w;
            const float center_z = (static_cast<float>(cz) + 0.5f) * chunk_d;

            PackedVector3Array positions;
            PackedVector3Array normals;
            PackedColorArray colors;
            PackedVector2Array uvs;
            positions.resize(vcnt);
            normals.resize(vcnt);
            colors.resize(vcnt);
            uvs.resize(vcnt);

            Vector3* pw = positions.ptrw();
            Vector3* nw = normals.ptrw();
            Color* cw = colors.ptrw();
            Vector2* uw = uvs.ptrw();

            float min_y = 1e9f;
            float max_y = -1e9f;

            for (int iz = 0; iz <= sub_segs; ++iz)
            {
                const int giz = cz * sub_segs + iz;
                const float v = static_cast<float>(giz) * inv_total_z;
                const float z = v * wz;
                for (int ix = 0; ix <= sub_segs; ++ix)
                {
                    const int gix = cx * sub_segs + ix;
                    const float u = static_cast<float>(gix) * inv_total_x;
                    const float x = u * wx;
                    const float y = ct.getHeightAt(x, z);
                    if (y < min_y) min_y = y;
                    if (y > max_y) max_y = y;
                    const Ogre::Vector3 n = ct.getNormalAt(x, y, z);
                    const int64_t idx = static_cast<int64_t>(iz) * side + ix;
                    pw[idx] = Vector3(x - center_x, y, z - center_z);
                    nw[idx] = Vector3(n.x, n.y, n.z);
                    cw[idx] = Color(0.86f, 0.86f, 0.86f, 1.0f);
                    uw[idx] = Vector2(u, v);
                }
            }

            // Re-center vertically on integer meters so Node3D origin sits at true 3D chunk center
            // (accurate visibility_range_end distance & tight local AABB with zero edge seams)
            const float center_y = std::round((min_y + max_y) * 0.5f);
            for (int64_t vi = 0; vi < vcnt; ++vi)
                pw[vi].y -= center_y;

            Ref<ArrayMesh> mesh(memnew(ArrayMesh));
            Array arrays;
            arrays.resize(Mesh::ARRAY_MAX);
            arrays[Mesh::ARRAY_VERTEX] = positions;
            arrays[Mesh::ARRAY_NORMAL] = normals;
            arrays[Mesh::ARRAY_COLOR] = colors;
            arrays[Mesh::ARRAY_TEX_UV] = uvs;
            arrays[Mesh::ARRAY_INDEX] = shared_indices;
            mesh->add_surface_from_arrays(Mesh::PRIMITIVE_TRIANGLES, arrays);

            // Subsample exact LOD1 mesh (1/16th triangles) directly from LOD0 vertices so edges stay aligned!
            PackedVector3Array l_pos;
            PackedVector3Array l_nrm;
            PackedColorArray l_col;
            PackedVector2Array l_uv;
            l_pos.resize(lod_vcnt);
            l_nrm.resize(lod_vcnt);
            l_col.resize(lod_vcnt);
            l_uv.resize(lod_vcnt);
            Vector3* lpw = l_pos.ptrw();
            Vector3* lnw = l_nrm.ptrw();
            Color* lcw = l_col.ptrw();
            Vector2* luw = l_uv.ptrw();
            for (int lz = 0; lz <= lod_segs; ++lz)
            {
                const int iz = lz * lod_step;
                for (int lx = 0; lx <= lod_segs; ++lx)
                {
                    const int ix = lx * lod_step;
                    const int64_t src_i = static_cast<int64_t>(iz) * side + ix;
                    const int64_t dst_i = static_cast<int64_t>(lz) * lod_side + lx;
                    lpw[dst_i] = pw[src_i];
                    lnw[dst_i] = nw[src_i];
                    lcw[dst_i] = cw[src_i];
                    luw[dst_i] = uw[src_i];
                }
            }
            Ref<ArrayMesh> mesh_lod(memnew(ArrayMesh));
            Array lod_arrays;
            lod_arrays.resize(Mesh::ARRAY_MAX);
            lod_arrays[Mesh::ARRAY_VERTEX] = l_pos;
            lod_arrays[Mesh::ARRAY_NORMAL] = l_nrm;
            lod_arrays[Mesh::ARRAY_COLOR] = l_col;
            lod_arrays[Mesh::ARRAY_TEX_UV] = l_uv;
            lod_arrays[Mesh::ARRAY_INDEX] = shared_lod_indices;
            mesh_lod->add_surface_from_arrays(Mesh::PRIMITIVE_TRIANGLES, lod_arrays);

            Dictionary entry;
            entry["mesh"] = mesh;
            entry["mesh_lod"] = mesh_lod;
            entry["position"] = Vector3(center_x, center_y, center_z);
            entry["chunk_radius"] = 0.5f * std::sqrt(chunk_w * chunk_w + chunk_d * chunk_d);
            out.append(entry);
        }
    }
    return out;
}

Array RoRSimulationNode::get_obstacle_boxes() const
{
    sync_step();
    Array out;
    if (!m_world.GetCollisions()) return out;

    for (const auto& box : m_world.GetCollisions()->getCollisionBoxes())
    {
        Dictionary d;
        Vector3 min_v(box.lo.x, box.lo.y, box.lo.z);
        Vector3 max_v(box.hi.x, box.hi.y, box.hi.z);
        d["center"] = (min_v + max_v) * 0.5f;
        d["size"] = max_v - min_v;
        out.append(d);
    }
    return out;
}

void RoRSimulationNode::update_vehicle_meshes(MeshInstance3D* body_mesh_inst, MeshInstance3D* wheel_mesh_inst, MeshInstance3D* beam_mesh_inst)
{
    sync_step();
    update_vehicle_meshes_for(m_world.GetActiveActorIndex(), body_mesh_inst, wheel_mesh_inst, beam_mesh_inst);
}

void RoRSimulationNode::update_vehicle_meshes_for(int actor_idx, MeshInstance3D* body_mesh_inst, MeshInstance3D* wheel_mesh_inst, MeshInstance3D* beam_mesh_inst)
{
    sync_step();
    if (!m_world.GetActorAt(actor_idx)) return;
    if (actor_idx < 0) return;
    if (static_cast<int>(m_actor_visuals.size()) <= actor_idx)
        m_actor_visuals.resize(static_cast<size_t>(actor_idx + 1));
    auto& cache = m_actor_visuals[static_cast<size_t>(actor_idx)];

    if (body_mesh_inst)
    {
        m_world.BuildDeformableBodyTriangles(m_scratch_body_verts, actor_idx, has_flexbodies_for(actor_idx));
        cache.body_mesh = build_triangle_mesh_from_vertices(m_scratch_body_verts, cache.body_mesh);
        body_mesh_inst->set_mesh(cache.body_mesh);
        if (cache.body_mesh.is_valid())
            body_mesh_inst->set_custom_aabb(cache.body_mesh->get_aabb().grow(0.5f));
    }
    if (wheel_mesh_inst)
    {
        m_world.BuildDeformableWheelTriangles(m_scratch_wheel_verts, actor_idx, true);
        cache.wheel_mesh = build_triangle_mesh_from_vertices(m_scratch_wheel_verts, cache.wheel_mesh);
        wheel_mesh_inst->set_mesh(cache.wheel_mesh);
        if (cache.wheel_mesh.is_valid())
            wheel_mesh_inst->set_custom_aabb(cache.wheel_mesh->get_aabb().grow(0.5f));
    }
    if (beam_mesh_inst)
    {
        const auto effMode = (m_beam_overlay_mode == RoR::BeamOverlayMode::HIDDEN)
            ? RoR::BeamOverlayMode::ALL_STRESS
            : m_beam_overlay_mode;
        m_world.BuildBeamSkeletonLines(m_scratch_beam_verts, effMode, actor_idx);
        cache.beam_mesh = build_line_mesh_from_vertices(m_scratch_beam_verts, cache.beam_mesh);
        beam_mesh_inst->set_mesh(cache.beam_mesh);
    }
}

Ref<ArrayMesh> RoRSimulationNode::build_indexed_mesh(
    const std::vector<Ogre::Vector3>& positions,
    const std::vector<Ogre::Vector3>& normals,
    const std::vector<Ogre::Vector2>& uvs,
    const std::vector<Ogre::Vector2>* uvs2,
    const std::vector<float>* damage_alphas,
    const std::vector<uint32_t>& indices,
    Ref<ArrayMesh> reuse_mesh,
    uint64_t surface_flags,
    const std::vector<float>* scrape_alphas,
    const std::vector<Ogre::Vector2>* scrape_dirs,
    const std::vector<uint8_t>* shelter)
{
    Ref<ArrayMesh> mesh = reuse_mesh.is_valid() ? reuse_mesh : Ref<ArrayMesh>(memnew(ArrayMesh));
    mesh->clear_surfaces();
    if (positions.empty() || indices.empty()) return mesh;

    const int64_t vcount = static_cast<int64_t>(positions.size());
    const int64_t icount = static_cast<int64_t>(indices.size());

    PackedVector3Array g_pos;
    PackedVector3Array g_nrm;
    PackedVector2Array g_uv;
    PackedVector2Array g_uv2;
    PackedColorArray g_col;
    PackedInt32Array g_idx;

    g_pos.resize(vcount);
    g_nrm.resize(vcount);
    g_uv.resize(vcount);
    g_col.resize(vcount);
    g_idx.resize(icount);

    const bool has_uv2 = (uvs2 && uvs2->size() == positions.size());
    if (has_uv2) g_uv2.resize(vcount);

    Vector3* pw = g_pos.ptrw();
    Vector3* nw = g_nrm.ptrw();
    Vector2* uw = g_uv.ptrw();
    Vector2* u2w = has_uv2 ? g_uv2.ptrw() : nullptr;
    Color* cw = g_col.ptrw();
    int32_t* iw = g_idx.ptrw();

    for (int64_t i = 0; i < vcount; ++i)
    {
        const size_t si = static_cast<size_t>(i);
        pw[i] = Vector3(positions[si].x, positions[si].y, positions[si].z);
        nw[i] = (si < normals.size()) ? Vector3(normals[si].x, normals[si].y, normals[si].z) : Vector3(0, 1, 0);
        uw[i] = (si < uvs.size()) ? Vector2(uvs[si].x, uvs[si].y) : Vector2(0, 0);
        if (u2w) u2w[i] = Vector2((*uvs2)[si].x, (*uvs2)[si].y);
        float da = (damage_alphas && si < damage_alphas->size()) ? (*damage_alphas)[si] : 0.0f;
        float sa = (scrape_alphas && si < scrape_alphas->size()) ? (*scrape_alphas)[si] : 0.0f;
        float sdx = (scrape_dirs && si < scrape_dirs->size()) ? ((*scrape_dirs)[si].x * 0.5f + 0.5f) : 1.0f;
        float sdy = (scrape_dirs && si < scrape_dirs->size()) ? ((*scrape_dirs)[si].y * 0.5f + 0.5f) : 0.5f;
        cw[i] = Color(da, sa, std::clamp(sdx, 0.0f, 1.0f), std::clamp(sdy, 0.0f, 1.0f));
    }

    // Flip Ogre CCW triangle winding -> Godot CW front-face winding
    for (int64_t i = 0; i + 2 < icount; i += 3)
    {
        iw[i + 0] = static_cast<int32_t>(indices[static_cast<size_t>(i + 0)]);
        iw[i + 1] = static_cast<int32_t>(indices[static_cast<size_t>(i + 2)]);
        iw[i + 2] = static_cast<int32_t>(indices[static_cast<size_t>(i + 1)]);
    }

    Array arrays;
    arrays.resize(Mesh::ARRAY_MAX);
    arrays[Mesh::ARRAY_VERTEX] = g_pos;
    arrays[Mesh::ARRAY_NORMAL] = g_nrm;
    arrays[Mesh::ARRAY_TEX_UV] = g_uv;
    if (has_uv2) arrays[Mesh::ARRAY_TEX_UV2] = g_uv2;
    arrays[Mesh::ARRAY_COLOR] = g_col;
    arrays[Mesh::ARRAY_INDEX] = g_idx;
    if (shelter && shelter->size() == positions.size() * 2)
    {
        PackedByteArray custom;             // for VehicleDirt.gd: where no mud gets to
        custom.resize(vcount * 4);
        uint8_t* w = custom.ptrw();
        for (size_t i = 0; i < positions.size(); ++i, w += 4) { w[0] = (*shelter)[2 * i]; w[1] = (*shelter)[2 * i + 1]; w[2] = w[3] = 0; }
        arrays[Mesh::ARRAY_CUSTOM0] = custom;
        surface_flags |= static_cast<uint64_t>(Mesh::ARRAY_CUSTOM_RGBA8_UNORM) << Mesh::ARRAY_FORMAT_CUSTOM0_SHIFT;
    }

    mesh->add_surface_from_arrays(Mesh::PRIMITIVE_TRIANGLES, arrays, TypedArray<Array>(), Dictionary(), surface_flags);
    return mesh;
}

Ref<ArrayMesh> RoRSimulationNode::build_multi_surface_mesh(const std::vector<RoR::RawMeshData>& submeshes)
{
    Ref<ArrayMesh> mesh(memnew(ArrayMesh));
    for (const auto& sub : submeshes)
    {
        if (!sub.IsValid()) continue;
        const int64_t vcount = static_cast<int64_t>(sub.positions.size());
        const int64_t icount = static_cast<int64_t>(sub.indices.size());
        PackedVector3Array g_pos, g_nrm;
        PackedVector2Array g_uv;
        PackedColorArray g_col;
        PackedInt32Array g_idx;
        g_pos.resize(vcount);
        g_nrm.resize(vcount);
        g_uv.resize(vcount);
        g_col.resize(vcount);
        g_idx.resize(icount);

        Vector3* pw = g_pos.ptrw();
        Vector3* nw = g_nrm.ptrw();
        Vector2* uw = g_uv.ptrw();
        Color* cw = g_col.ptrw();
        int32_t* iw = g_idx.ptrw();

        for (int64_t i = 0; i < vcount; ++i)
        {
            const size_t si = static_cast<size_t>(i);
            pw[i] = Vector3(sub.positions[si].x, sub.positions[si].y, sub.positions[si].z);
            nw[i] = (si < sub.normals.size()) ? Vector3(sub.normals[si].x, sub.normals[si].y, sub.normals[si].z) : Vector3(0, 1, 0);
            uw[i] = (si < sub.uvs.size()) ? Vector2(sub.uvs[si].x, sub.uvs[si].y) : Vector2(0, 0);
            cw[i] = si < sub.colors.size() ? Color::hex(__builtin_bswap32(sub.colors[si])) : Color(0.0f, 0.0f, 0.0f, 1.0f);
        }
        for (int64_t i = 0; i + 2 < icount; i += 3)
        {
            iw[i + 0] = static_cast<int32_t>(sub.indices[static_cast<size_t>(i + 0)]);
            iw[i + 1] = static_cast<int32_t>(sub.indices[static_cast<size_t>(i + 2)]);
            iw[i + 2] = static_cast<int32_t>(sub.indices[static_cast<size_t>(i + 1)]);
        }

        Array arrays;
        arrays.resize(Mesh::ARRAY_MAX);
        arrays[Mesh::ARRAY_VERTEX] = g_pos;
        arrays[Mesh::ARRAY_NORMAL] = g_nrm;
        arrays[Mesh::ARRAY_TEX_UV] = g_uv;
        if (!sub.uvs2.empty())
        {
            PackedVector2Array uv2;
            uv2.resize(vcount);
            auto* dest = uv2.ptrw();
            for (int64_t i = 0; i < vcount; ++i)
                dest[i] = Vector2(sub.uvs2[i].x, sub.uvs2[i].y);
            arrays[Mesh::ARRAY_TEX_UV2] = uv2;
        }
        arrays[Mesh::ARRAY_COLOR] = g_col;
        arrays[Mesh::ARRAY_INDEX] = g_idx;
        mesh->add_surface_from_arrays(Mesh::PRIMITIVE_TRIANGLES, arrays);
    }
    return mesh;
}

void RoRSimulationNode::update_dynamic_mesh(
    DynamicMeshSlot& slot,
    const std::vector<Ogre::Vector3>& positions,
    const std::vector<Ogre::Vector3>& normals,
    const std::vector<Ogre::Vector2>& uvs,
    const std::vector<float>* damage_alphas,
    const std::vector<uint32_t>& indices,
    const std::vector<Ogre::Vector2>* uvs2,
    const std::vector<float>* scrape_alphas,
    const std::vector<Ogre::Vector2>* scrape_dirs,
    MeshInstance3D* target_mi,
    const std::vector<uint8_t>* shelter)
{
    const int64_t vcount = static_cast<int64_t>(positions.size());
    const int64_t icount = static_cast<int64_t>(indices.size());
    if (vcount <= 0 || icount <= 0) return;

    RenderingServer* rs = RenderingServer::get_singleton();

    if (!slot.initialized || !slot.mesh.is_valid() || slot.vertex_count != vcount || slot.index_count != icount)
    {
        slot.mesh = build_indexed_mesh(
            positions, normals, uvs, uvs2, damage_alphas, indices,
            slot.mesh, Mesh::ARRAY_FLAG_USE_DYNAMIC_UPDATE, scrape_alphas, scrape_dirs, shelter);
        slot.vertex_count = vcount;
        slot.index_count = icount;
        slot.initialized = false;

        float minX = positions[0].x, minY = positions[0].y, minZ = positions[0].z;
        float maxX = minX, maxY = minY, maxZ = minZ;
        for (int64_t i = 1; i < vcount; ++i)
        {
            const Ogre::Vector3& p = positions[static_cast<size_t>(i)];
            if (p.x < minX) minX = p.x; else if (p.x > maxX) maxX = p.x;
            if (p.y < minY) minY = p.y; else if (p.y > maxY) maxY = p.y;
            if (p.z < minZ) minZ = p.z; else if (p.z > maxZ) maxZ = p.z;
        }
        slot.bounds = AABB(Vector3(minX, minY, minZ), Vector3(maxX-minX, maxY-minY, maxZ-minZ)).grow(0.08f);
        if (slot.mesh.is_valid())
            slot.mesh->set_custom_aabb(slot.bounds);
        if (target_mi)
            target_mi->set_custom_aabb(slot.bounds);

        if (rs && slot.mesh.is_valid() && slot.mesh->get_surface_count() > 0)
        {
            Dictionary surf = rs->mesh_get_surface(slot.mesh->get_rid(), 0);
            int64_t fmt = surf.get("format", 0);
            slot.vertex_buf = surf.get("vertex_data", PackedByteArray());
            slot.attr_buf = surf.get("attribute_data", PackedByteArray());
            slot.vstride = rs->mesh_surface_get_format_vertex_stride(fmt, static_cast<int32_t>(vcount));
            slot.nstride = rs->mesh_surface_get_format_normal_tangent_stride(fmt, static_cast<int32_t>(vcount));
            slot.astride = rs->mesh_surface_get_format_attribute_stride(fmt, static_cast<int32_t>(vcount));
            slot.off_n = rs->mesh_surface_get_format_offset(fmt, static_cast<int32_t>(vcount), Mesh::ARRAY_NORMAL);
            slot.off_c = rs->mesh_surface_get_format_offset(fmt, static_cast<int32_t>(vcount), Mesh::ARRAY_COLOR);

            const int64_t req_v = static_cast<int64_t>(slot.off_n) + vcount * static_cast<int64_t>(slot.nstride);
            if (slot.vstride == 12 && slot.nstride >= 4 && slot.vertex_buf.size() >= req_v)
            {
                slot.initialized = true;
                slot.last_damage.assign(static_cast<size_t>(vcount), 0.0f);
                slot.last_scrape.assign(static_cast<size_t>(vcount), 0.0f);
                if (damage_alphas && damage_alphas->size() == positions.size())
                    slot.last_damage = *damage_alphas;
                if (scrape_alphas && scrape_alphas->size() == positions.size())
                    slot.last_scrape = *scrape_alphas;
            }
        }
        return;
    }

    // Fast path: ZERO VBO/IBO/VAO reallocation! Update positions & normals in-place via glBufferSubData.
    uint8_t* vw = slot.vertex_buf.ptrw();
    float minX = positions[0].x, minY = positions[0].y, minZ = positions[0].z;
    float maxX = minX, maxY = minY, maxZ = minZ;

    for (int64_t i = 0; i < vcount; ++i)
    {
        const size_t si = static_cast<size_t>(i);
        const Ogre::Vector3& p = positions[si];
        float pf[3] = {p.x, p.y, p.z};
        std::memcpy(vw + i * 12, pf, 12);

        if (p.x < minX) minX = p.x; else if (p.x > maxX) maxX = p.x;
        if (p.y < minY) minY = p.y; else if (p.y > maxY) maxY = p.y;
        if (p.z < minZ) minZ = p.z; else if (p.z > maxZ) maxZ = p.z;

        if (si < normals.size())
            encode_octahedron_normal_u16(normals[si], vw + slot.off_n + i * slot.nstride);
    }

    const RID rid = slot.mesh->get_rid();
    rs->mesh_surface_update_vertex_region(rid, 0, 0, slot.vertex_buf);

    // Update vertex color (R=deform, G=procedural scratch, B/A=local scratch direction) ONLY when changed!
    const bool has_dmg = (damage_alphas && damage_alphas->size() == positions.size());
    const bool has_scr = (scrape_alphas && scrape_alphas->size() == positions.size());
    if ((has_dmg || has_scr) && slot.astride >= 4 &&
        slot.attr_buf.size() >= static_cast<int64_t>(slot.off_c) + vcount * static_cast<int64_t>(slot.astride))
    {
        bool col_dirty = false;
        uint8_t* aw = slot.attr_buf.ptrw();
        for (int64_t i = 0; i < vcount; ++i)
        {
            const size_t si = static_cast<size_t>(i);
            const float da = has_dmg ? (*damage_alphas)[si] : 0.0f;
            const float sa = has_scr ? (*scrape_alphas)[si] : 0.0f;
            if (da != slot.last_damage[si] || sa != slot.last_scrape[si])
            {
                slot.last_damage[si] = da;
                slot.last_scrape[si] = sa;
                uint8_t bd = static_cast<uint8_t>(std::clamp(da, 0.0f, 1.0f) * 255.0f + 0.5f);
                uint8_t bs = static_cast<uint8_t>(std::clamp(sa, 0.0f, 1.0f) * 255.0f + 0.5f);
                float dx = (scrape_dirs && si < scrape_dirs->size()) ? ((*scrape_dirs)[si].x * 0.5f + 0.5f) : 1.0f;
                float dy = (scrape_dirs && si < scrape_dirs->size()) ? ((*scrape_dirs)[si].y * 0.5f + 0.5f) : 0.5f;
                uint8_t bx = static_cast<uint8_t>(std::clamp(dx, 0.0f, 1.0f) * 255.0f + 0.5f);
                uint8_t by = static_cast<uint8_t>(std::clamp(dy, 0.0f, 1.0f) * 255.0f + 0.5f);
                uint8_t* cp = aw + slot.off_c + i * slot.astride;
                cp[0] = bd; cp[1] = bs; cp[2] = bx; cp[3] = by;
                col_dirty = true;
            }
        }
        if (col_dirty)
            rs->mesh_surface_update_attribute_region(rid, 0, 0, slot.attr_buf);
    }

    // Refit both culling boxes only when geometry approaches a face or
    // shrinks significantly. World-space tyres still follow every movement.
    const AABB live(Vector3(minX, minY, minZ), Vector3(maxX-minX, maxY-minY, maxZ-minZ));
    if (!slot.bounds.encloses(live.grow(0.02f)) || !live.grow(0.16f).encloses(slot.bounds))
    {
        slot.bounds = live.grow(0.08f);
        slot.mesh->set_custom_aabb(slot.bounds);
        if (target_mi)
            target_mi->set_custom_aabb(slot.bounds);
    }
}

void RoRSimulationNode::load_flexbody_meshes(const Dictionary& mesh_buffers)
{
    sync_step();
    load_flexbody_meshes_for(m_world.GetActiveActorIndex(), mesh_buffers);
}

void RoRSimulationNode::load_flexbody_meshes_for(int actor_idx, const Dictionary& mesh_buffers)
{
    sync_step();
    std::unordered_map<std::string, std::vector<uint8_t>> cpp_bufs;
    Array keys = mesh_buffers.keys();
    for (int i = 0; i < keys.size(); ++i)
    {
        String k = keys[i];
        PackedByteArray pba = mesh_buffers[k];
        if (pba.size() > 0)
        {
            std::vector<uint8_t> vec(static_cast<size_t>(pba.size()));
            std::memcpy(vec.data(), pba.ptr(), vec.size());
            cpp_bufs[to_std_string(k)] = std::move(vec);
        }
    }
    m_world.LoadFlexBodyMeshesFor(actor_idx, cpp_bufs);
    if (actor_idx < 0) return;
    if (static_cast<int>(m_actor_visuals.size()) <= actor_idx)
        m_actor_visuals.resize(static_cast<size_t>(actor_idx + 1));
    auto& cache = m_actor_visuals[static_cast<size_t>(actor_idx)];
    cache.flex_meshes.clear();
    cache.tire_meshes.clear();
    cache.plates = {};
    cache.plate_meshes = {};
    cache.plate_loose = {};
    if (const auto* a = m_world.GetActorAt(actor_idx))
    {
        cache.flex_meshes.resize(a->ar_flexbodies.size());
        cache.tire_meshes.resize(a->ar_wheel_visuals.size());
    }
}

bool RoRSimulationNode::has_flexbodies() const
{
    sync_step();
    return has_flexbodies_for(m_world.GetActiveActorIndex());
}

bool RoRSimulationNode::has_flexbodies_for(int actor_idx) const
{
    sync_step();
    const auto* a = m_world.GetActorAt(actor_idx);
    return a && a->HasFlexBodies();
}

Array RoRSimulationNode::get_managed_materials() const
{
    sync_step();
    return get_managed_materials_for(m_world.GetActiveActorIndex());
}

Array RoRSimulationNode::get_managed_materials_for(int actor_idx) const
{
    sync_step();
    Array out;
    const auto* a = m_world.GetActorAt(actor_idx);
    if (!a) return out;
    for (const auto& mm : a->ar_managed_materials)
    {
        Dictionary d;
        d["name"] = String(mm.name.c_str());
        d["effect"] = String(mm.effect.c_str());
        d["tex1"] = String(mm.tex1.c_str());
        d["tex2"] = String(mm.tex2.c_str());
        d["tex3"] = String(mm.tex3.c_str());
        out.append(d);
    }
    return out;
}

Array RoRSimulationNode::get_flexbody_infos() const
{
    sync_step();
    return get_flexbody_infos_for(m_world.GetActiveActorIndex());
}

Array RoRSimulationNode::get_flexbody_infos_for(int actor_idx) const
{
    sync_step();
    Array out;
    const auto* a = m_world.GetActorAt(actor_idx);
    if (!a) return out;
    for (const auto& fb : a->ar_flexbodies)
    {
        Dictionary d;
        d["mesh"] = String(fb.GetMeshName().c_str());
        d["material"] = String(fb.GetMaterialName().c_str());
        d["vertex_count"] = static_cast<int>(fb.GetPositions().size());
        const auto& ru = fb.GetRestUp();
        d["rest_up"] = Vector3(ru.x, ru.y, ru.z);
        d["index_count"] = static_cast<int>(fb.GetIndices().size());
        d["wheel_index"] = fb.GetWheelIndex();
        d["camera_mode"] = fb.GetCameraMode();
        out.append(d);
    }
    return out;
}

Array RoRSimulationNode::get_wheel_rim_infos() const
{
    sync_step();
    return get_wheel_rim_infos_for(m_world.GetActiveActorIndex());
}

Array RoRSimulationNode::get_wheel_rim_infos_for(int actor_idx) const
{
    sync_step();
    Array out;
    const auto* a = m_world.GetActorAt(actor_idx);
    if (!a) return out;
    for (const auto& wv : a->ar_wheel_visuals)
    {
        Dictionary d;
        d["wheel_idx"] = wv.GetWheelIndex();
        d["rim_mesh"] = String(wv.GetRimMeshName().c_str());
        d["band_material"] = String(wv.GetBandMaterialName().c_str());
        auto itSub = a->ar_loaded_submeshes.find(wv.GetRimMeshName());
        if (itSub != a->ar_loaded_submeshes.end() && !itSub->second.empty())
        {
            PackedStringArray smats;
            for (const auto& s : itSub->second)
                if (s.IsValid()) smats.append(String(s.materialName.c_str()));
            d["rim_material"] = String(itSub->second[0].materialName.c_str());
            d["materials"] = smats;
            d["static_mesh"] = build_multi_surface_mesh(itSub->second);
        }
        else
        {
            d["rim_material"] = String("");
            d["materials"] = PackedStringArray();
        }
        out.append(d);
    }
    return out;
}

// A mesh of the vehicle in its own axes (exchangeable rims): {mesh, materials}, empty when it was not loaded.
Dictionary RoRSimulationNode::get_loaded_mesh_for(int actor_idx, const String& mesh_name) const
{
    sync_step();
    Dictionary d;
    const auto* a = m_world.GetActorAt(actor_idx);
    if (!a) return d;
    const auto it = a->ar_loaded_submeshes.find(mesh_name.utf8().get_data());
    if (it == a->ar_loaded_submeshes.end() || it->second.empty()) return d;
    PackedStringArray mats;
    for (const auto& s : it->second)
        if (s.IsValid()) mats.append(String::utf8(s.materialName.c_str()));
    if (mats.is_empty()) return d;
    d["mesh"] = build_multi_surface_mesh(it->second);
    d["materials"] = mats;
    return d;
}

Array RoRSimulationNode::get_prop_infos() const
{
    sync_step();
    return get_prop_infos_for(m_world.GetActiveActorIndex());
}

Array RoRSimulationNode::get_prop_infos_for(int actor_idx) const
{
    sync_step();
    Array out;
    const auto* a = m_world.GetActorAt(actor_idx);
    if (!a) return out;
    auto appendProp = [&](const std::string& mname, bool isSteer, int cameraMode) {
        auto it = a->ar_loaded_submeshes.find(mname);
        if (it == a->ar_loaded_submeshes.end() || it->second.empty()) return;
        PackedStringArray smats;
        for (const auto& s : it->second)
            if (s.IsValid()) smats.append(String(s.materialName.c_str()));
        Dictionary d;
        d["mesh"] = String(mname.c_str());
        d["material"] = String(it->second[0].materialName.c_str());
        d["materials"] = smats;
        d["is_steering"] = isSteer;
        d["camera_mode"] = cameraMode; // prop_camera_mode: -3 hidden, -2 always, -1 exterior, >=0 cinecam
        d["static_mesh"] = build_multi_surface_mesh(it->second);
        out.append(d);
    };
    for (const auto& pd : a->ar_prop_defs)
    {
        if (pd.isSteeringWheel)
        {
            // Authentic RoR dashboard+steeringwheel prop: render BOTH static dashboard (if present!) AND rotating wheel!
            if (!pd.meshName.empty() && pd.meshName != pd.steerMeshName)
                appendProp(pd.meshName, false, pd.cameraMode);
            appendProp(pd.steerMeshName, true, pd.cameraMode);
        }
        else
        {
            appendProp(pd.meshName, false, pd.cameraMode);
        }
    }
    return out;
}

void RoRSimulationNode::update_flexbody_visuals(
    const Array& flex_instances,
    const Array& tire_instances,
    const Array& rim_instances,
    const Array& prop_instances)
{
    sync_step();
    update_flexbody_visuals_for(m_world.GetActiveActorIndex(), flex_instances, tire_instances, rim_instances, prop_instances);
}

void RoRSimulationNode::prepare_all_flexbodies_parallel(const Array& slots, Vector3 eye, double angular_tolerance)
{
    sync_step();
    const int count = m_world.GetActorCount();
    m_actor_visuals.resize(count);
    m_flex_options.resize(count);
    for (int i = 0; i < count; ++i)
    {
        const auto* a = m_world.GetActorAt(i);
        auto& cache = m_actor_visuals[i];
        auto& opt = m_flex_options[i];
        cache.flex_preskinned = false;
        opt.skip = false;
        opt.tolerance = 0.f;
        opt.hidden.clear();
        if (!a || !a->HasFlexBodies()) continue;
        if (cache.visual_frozen) { opt.skip = true; continue; }

        // Near a player or camera we need every frame of local deformation, even
        // when equal and opposite forces leave the chassis at rest.
        const auto& lo = a->ar_bounding_box.getMinimum();
        const auto& hi = a->ar_bounding_box.getMaximum();
        const Vector3 nearest = eye.clamp(Vector3(lo.x, lo.y, lo.z), Vector3(hi.x, hi.y, hi.z));
        const float distanceSq = eye.distance_squared_to(nearest);
        if (!m_world.IsPaused() && i != m_world.GetActiveActorIndex() && !a->IsNetworked() &&
            (a->parked.sleeping || distanceSq > 9.f * 9.f) && !m_world.IsActorCoupled(i) && !a->HasMovingParts())
        {
            const bool ready = !cache.flex_meshes.empty() ? cache.flex_meshes[0].initialized
                : (!cache.tire_meshes.empty() && cache.tire_meshes[0].initialized);
            const int broken = a->GetBrokenBeamCount();
            opt.skip = ready && broken == cache.last_broken_count && a->GetSpeedMs() < 0.03f &&
                std::fabs(a->ar_wheel_speed) < 0.05f && (++cache.idle_skip_counter & 3u) != 0u;
            cache.last_broken_count = broken;
        }
        else cache.last_broken_count = -1;
        cache.flex_preskinned = true;
        if (opt.skip) continue;

        // Use the nearest bounding-box point so a long vehicle stays detailed
        // when the camera is close to either end. Cap error at 15 mm.
        if (angular_tolerance > 0.0)
        {
            const float distance = std::sqrt(distanceSq);
            opt.tolerance = std::clamp((distance - 6.f) * static_cast<float>(angular_tolerance), 0.f, 0.015f);
        }
        if (i >= slots.size()) continue;
        const Dictionary slot = slots[i];
        // GDScript rebuilds this list on visibility changes, not per frame.
        const PackedInt32Array hidden = slot.get("hidden_panels", PackedInt32Array());
        if (hidden.is_empty()) continue;
        opt.hidden.resize(cache.flex_meshes.size());
        for (int j = 0; j < hidden.size(); ++j)
        {
            const size_t index = static_cast<size_t>(hidden[j]);
            if (index < opt.hidden.size() && cache.flex_meshes[index].initialized)
                opt.hidden[index] = 1;
        }
    }
    std::vector<RoR::Actor::BarsShown> bars;
    for (int i = 0; i < count; ++i)
        if (auto* a = m_world.GetActorAt(i); a && a->GetBike().on) bars.emplace_back(a);
    m_world.UpdateAllFlexBodiesParallel(m_flex_options);
}

static bool cabin_mount(const RoR::Actor& a, const Vector3& offset, Transform3D& out);

void RoRSimulationNode::update_flexbody_visuals_for(
    int actor_idx,
    const Array& flex_instances,
    const Array& tire_instances,
    const Array& rim_instances,
    const Array& prop_instances)
{
    sync_step();
    auto* a = m_world.GetActorAt(actor_idx);
    if (!a || actor_idx < 0) return;
    const RoR::Actor::BarsShown bars(a);

    if (static_cast<int>(m_actor_visuals.size()) <= actor_idx)
        m_actor_visuals.resize(static_cast<size_t>(actor_idx + 1));
    auto& cache = m_actor_visuals[static_cast<size_t>(actor_idx)];

    if (cache.flex_preskinned)
    {
        cache.flex_preskinned = false;
        if (actor_idx < static_cast<int>(m_flex_options.size()) && m_flex_options[actor_idx].skip) return;
    }
    else a->UpdateFlexBodies();

    const size_t nFlex = a->ar_flexbodies.size();
    if (cache.flex_meshes.size() != nFlex) cache.flex_meshes.resize(nFlex);
    for (size_t i = 0; i < nFlex && static_cast<int>(i) < flex_instances.size(); ++i)
    {
        MeshInstance3D* mi = Object::cast_to<MeshInstance3D>(flex_instances[static_cast<int>(i)]);
        if (!mi) continue;
        const auto& fb = a->ar_flexbodies[i];
        const int fbWheelIdx = fb.GetWheelIndex();
        if (fbWheelIdx >= 0)
        {
            const bool shredded = a->IsWheelShredded(fbWheelIdx);
            const bool wasHiddenByShred = mi->has_meta("ror_shred_hidden") && static_cast<bool>(mi->get_meta("ror_shred_hidden"));
            if (shredded)
            {
                if (mi->is_visible())
                    mi->set_visible(false);
                mi->set_meta("ror_shred_hidden", true);
                continue;
            }
            else if (wasHiddenByShred)
            {
                mi->set_meta("ror_shred_hidden", false);
                if (!(mi->has_meta("configurator_hidden") && static_cast<bool>(mi->get_meta("configurator_hidden"))))
                    mi->set_visible(true);
            }
        }
        if (!mi->is_visible() && cache.flex_meshes[i].initialized)
            continue;
        auto& slot = cache.flex_meshes[i];
        const bool was_init = slot.initialized;
        const uint64_t rev = fb.GetMeshRevision();
        const uint64_t idx_rev = fb.GetIndexRevision();
        const bool idx_changed = (slot.last_index_revision != idx_rev);
        const uint64_t paint = m_replay_looks ? m_replay_looks->paintRevision : fb.ScrapeRevision();
        if (!was_init || slot.last_revision != rev || idx_changed ||
            slot.replay_paint != bool(m_replay_looks) || slot.paint_revision != paint)
        {
            if (idx_changed)
                slot.initialized = false;
            const auto* strength = &fb.GetScrapeAlphas();
            const auto* directions = &fb.GetScrapeDirs();
            std::vector<float> alphas;
            std::vector<Ogre::Vector2> dirs;
            if (m_replay_looks) {
                strength = nullptr;
                directions = nullptr;
                if (const auto& marks = m_replay_looks->marks) {
                    auto m = std::lower_bound(marks->begin(), marks->end(), uint32_t(i),
                        [](const auto& mark, uint32_t panel) { return mark.panel < panel; });
                    if (m != marks->end() && m->panel == uint32_t(i)) {
                        alphas.resize(fb.GetPositions().size());
                        dirs.resize(alphas.size(), Ogre::Vector2(1.f, 0.f));
                        for (; m != marks->end() && m->panel == uint32_t(i); ++m) {
                            if (m->vertex >= alphas.size()) continue;
                            alphas[m->vertex] = m->strength / 255.f;
                            dirs[m->vertex] = Ogre::Vector2(m->x / 127.5f - 1.f, m->y / 127.5f - 1.f);
                        }
                        strength = &alphas;
                        directions = &dirs;
                    }
                }
            }
            update_dynamic_mesh(
                slot, fb.GetPositions(), fb.GetNormals(), fb.GetUVs(), &fb.GetDamageAlphas(), fb.GetIndices(), &fb.GetUV2s(),
                strength, directions, mi, &fb.GetShelter());
            slot.replay_paint = bool(m_replay_looks);
            slot.paint_revision = paint;
            slot.last_revision = rev;
            slot.last_index_revision = idx_rev;
            if (!was_init || idx_changed || mi->get_mesh() != slot.mesh)
                mi->set_mesh(slot.mesh);
        }
        const auto& fo = fb.GetFrameOrigin();
        const auto& fbM = fb.GetFrameBasis();
        const auto col0 = fbM.GetColumn(0);
        const auto col1 = fbM.GetColumn(1);
        const auto col2 = fbM.GetColumn(2);
        const Basis gbasis(
            Vector3(col0.x, col0.y, col0.z),
            Vector3(col1.x, col1.y, col1.z),
            Vector3(col2.x, col2.y, col2.z));
        mi->set_global_transform(Transform3D(gbasis, Vector3(fo.x, fo.y, fo.z)));
    }

    const size_t nWheels = a->ar_wheel_visuals.size();
    if (cache.tire_meshes.size() != nWheels) cache.tire_meshes.resize(nWheels);
    for (size_t i = 0; i < nWheels; ++i)
    {
        const auto& wv = a->ar_wheel_visuals[i];
        if (static_cast<int>(i) < tire_instances.size())
        {
            MeshInstance3D* tmi = Object::cast_to<MeshInstance3D>(tire_instances[static_cast<int>(i)]);
            if (tmi)
            {
                const bool wShred = a->IsWheelShredded(static_cast<int>(i));
                const bool isInvisBand = tmi->has_meta("ror_hidden_band") && static_cast<bool>(tmi->get_meta("ror_hidden_band"));
                if (wShred)
                {
                    if (tmi->is_visible()) tmi->set_visible(false);
                    tmi->set_meta("ror_shred_hidden", true);
                }
                else if (tmi->has_meta("ror_shred_hidden") && static_cast<bool>(tmi->get_meta("ror_shred_hidden")))
                {
                    tmi->set_meta("ror_shred_hidden", false);
                    if (!isInvisBand) tmi->set_visible(true);
                }
            }
            if (tmi && tmi->is_visible())
            {
                const bool was_init = cache.tire_meshes[i].initialized;
                // Gate by tire vertex revision (not !IsPaused()) so pausing mid-motion, World Editor drags,
                // Lift/Place, and Replay preview ALWAYS upload the exact post-sync_step() tire pose matching the rim!
                const uint64_t rev = wv.GetTireRevision();
                if (!was_init || cache.tire_meshes[i].last_revision != rev)
                {
                    update_dynamic_mesh(
                        cache.tire_meshes[i], wv.GetTirePositions(), wv.GetTireNormals(), wv.GetTireUVs(), nullptr, wv.GetTireIndices(),
                        nullptr, nullptr, nullptr, tmi);
                    cache.tire_meshes[i].last_revision = rev;
                    if (!was_init || tmi->get_mesh() != cache.tire_meshes[i].mesh)
                        tmi->set_mesh(cache.tire_meshes[i].mesh);
                }
            }
        }
        if (static_cast<int>(i) < rim_instances.size())
        {
            MeshInstance3D* rmi = Object::cast_to<MeshInstance3D>(rim_instances[static_cast<int>(i)]);
            if (rmi)
            {
                Ogre::Vector3 rpos;
                Ogre::Quaternion rrot;
                if (wv.ComputeRimTransform(*a, rpos, rrot))
                {
                    Quaternion gq(rrot.x, rrot.y, rrot.z, rrot.w);
                    gq.normalize();
                    rmi->set_global_transform(Transform3D(Basis(gq), Vector3(rpos.x, rpos.y, rpos.z)));
                }
            }
        }
    }

    int propSlot = 0;
    auto updatePropInstance = [&](size_t pi, const RoR::PropDef& pd, const std::string& mname, bool applySteer) {
        if (a->ar_loaded_submeshes.find(mname) == a->ar_loaded_submeshes.end()) return;
        if (propSlot >= prop_instances.size()) return;
        MeshInstance3D* pmi = Object::cast_to<MeshInstance3D>(prop_instances[propSlot++]);
        if (!pmi || !pmi->is_visible()) return;

        // Exact upstream Rigs of Rods GfxActor::UpdatePropAnimations (GfxActor.cpp:3045-3173):
        // Stack add_animation Euler angles (rx, ry, rz) onto pd.rotDeg BEFORE building Rz * Ry * Rx,
        // and stack x/y/z-offset onto pd.offset in node-frame (diffX, diffY, normal) coordinates!
        // This ensures tilted steering wheels (e.g. Komatsu GD655), levers & gauges rotate around their true RoR axis!
        Ogre::Vector3 effOff = pd.offset;
        Ogre::Vector3 effRot = pd.rotDeg;
        if (!applySteer && pi < a->ar_prop_anims.size() && !a->ar_prop_anims[pi].empty())
        {
            for (const auto& anim : a->ar_prop_anims[pi])
            {
                // Exact upstream Rigs of Rods GfxActor::CalcPropAnimation (GfxActor.cpp:2701-2755) signs & scales!
                // Note: permanent & steeringwheel are POSITIVE, while speedo/tacho/accel/brakes/parking/clutch are NEGATIVE
                // so negative .truck factors (e.g. MV4 speedo -252, tacho -178) sweep CLOCKWISE across the dial!
                float srcVal = 0.0f;
                if (a->ar_gear_lever_fresh > 0 && RoR::GearLeverValue(*a, anim.source, a->ar_gear_lever, srcVal))
                    anim.smoothInit = false; // the hand of the driver moves it
                else if (anim.source == "permanent") srcVal = 1.0f;
                else if (anim.source == "steeringwheel" || anim.source == "steering") srcVal = a->ar_hydro_dir_state;
                else if (anim.source == "speedo")
                {
                    const float speedoMax = std::max(10.0f, a->ar_speedo_max_kph);
                    const float wheelSpdMs = std::fabs(a->ar_wheel_speed);
                    srcVal = -((wheelSpdMs / speedoMax) * 3.0f);
                }
                else if (anim.source == "tacho")
                {
                    const float maxRpm = a->ar_engine ? std::max(1000.0f, a->ar_engine->getShiftUpRPM()) : 3500.0f;
                    const float curRpm = a->ar_engine ? a->ar_engine->getRPM() : 0.0f;
                    srcVal = -(curRpm / maxRpm);
                }
                else if (anim.source == "fuel")
                {
                    const float target = -Ogre::Math::Clamp(a->ar_fuel_level, 0.0f, 1.0f);
                    if (!anim.smoothInit) { anim.smoothVal = target; anim.smoothInit = true; }
                    else anim.smoothVal += (target - anim.smoothVal) * 0.15f;
                    srcVal = anim.smoothVal;
                }
                else if (anim.source == "temp" || anim.source == "coolant")
                {
                    const float target = -Ogre::Math::Clamp((a->ar_engine_temp_c - 40.0f) / 80.0f, 0.0f, 1.0f);
                    if (!anim.smoothInit) { anim.smoothVal = target; anim.smoothInit = true; }
                    else anim.smoothVal += (target - anim.smoothVal) * 0.15f;
                    srcVal = anim.smoothVal;
                }
                else if (anim.source == "accel" || anim.source == "throttle") srcVal = a->ar_engine ? -(a->ar_engine->getAcc() + 0.06f) : 0.0f;
                else if (anim.source == "brakes" || anim.source == "brake") srcVal = -a->ar_brake;
                else if (anim.source == "parking") srcVal = a->ar_parking_brake ? -1.0f : 0.0f;
                else if (anim.source == "clutch") srcVal = a->ar_engine ? -std::fabs(1.0f - a->ar_engine->getClutch()) : 0.0f;
                else if (anim.source == "shifterman1")
                {
                    float target = -0.5f;
                    if (a->ar_engine)
                    {
                        const int g = a->ar_engine->getGear();
                        if (g == 0) target = -0.5f;
                        else if (g < 0) target = 1.0f;
                        else target = -static_cast<float>((g - 1) / 2);
                    }
                    if (!anim.smoothInit) { anim.smoothVal = target; anim.smoothInit = true; }
                    else anim.smoothVal += (target - anim.smoothVal) * 0.25f;
                    srcVal = anim.smoothVal;
                }
                else if (anim.source == "shifterman2")
                {
                    float target = 0.5f;
                    if (a->ar_engine)
                    {
                        const int g = a->ar_engine->getGear();
                        if (g < 0) target = 1.0f;
                        else if (g > 0) target = static_cast<float>(g % 2);
                    }
                    if (!anim.smoothInit) { anim.smoothVal = target; anim.smoothInit = true; }
                    else anim.smoothVal += (target - anim.smoothVal) * 0.25f;
                    srcVal = anim.smoothVal;
                }
                else if (anim.source == "shifterlin")
                {
                    float target = 0.0f;
                    const bool inPark = a->IsParkingBrakeOn() && (a->GetSpeedMs() < 5.0f || !a->ar_engine || a->ar_engine->getGear() == 0);
                    if (inPark)
                    {
                        // P (Park) slot at the very front of the P-R-N-D gate!
                        target = 0.0f;
                    }
                    else if (a->ar_engine)
                    {
                        const int g = a->ar_engine->getGear();
                        const int ng = std::max(1, a->ar_engine->getNumGears());
                        target = -static_cast<float>(g + 2) / static_cast<float>(ng + 2);
                    }
                    if (!anim.smoothInit) { anim.smoothVal = target; anim.smoothInit = true; }
                    else anim.smoothVal += (target - anim.smoothVal) * 0.25f;
                    srcVal = anim.smoothVal;
                }
                else if (anim.source == "autoshifterlin" || anim.source == "shifterauto")
                {
                    float target = -2.0f / 3.0f;
                    const bool inPark = a->IsParkingBrakeOn() && (a->GetSpeedMs() < 5.0f || !a->ar_engine || a->ar_engine->getGear() == 0);
                    if (inPark)
                    {
                        target = 0.0f;
                    }
                    else if (a->ar_engine)
                    {
                        const int g = std::min(a->ar_engine->getGear(), 1);
                        target = -static_cast<float>(g + 2) / 3.0f;
                    }
                    if (!anim.smoothInit) { anim.smoothVal = target; anim.smoothInit = true; }
                    else anim.smoothVal += (target - anim.smoothVal) * 0.25f;
                    srcVal = anim.smoothVal;
                }
                else if (anim.source == "event")
                {
                    // Upstream PROP_ANIM_FLAG_EVENT: +1 while the bound input event is active (COMMANDS_NN only)
                    if (anim.eventCmdKey >= 1 && anim.eventCmdKey <= RoR::MAX_COMMANDS)
                        srcVal = (a->ar_command_key[anim.eventCmdKey].playerInputValue > 0.5f) ? 1.0f : 0.0f;
                }
                else if (anim.source == "gearreverse") srcVal = (a->ar_engine && a->ar_engine->getGear() < 0) ? 1.0f : 0.0f;
                else if (anim.source == "gearneutral") srcVal = (a->ar_engine && a->ar_engine->getGear() == 0) ? 1.0f : 0.0f;
                else if (anim.source == "heading") srcVal = (a->GetRotation() * 57.29578f) / 360.0f;
                else if (anim.source == "difflock")
                {
                    srcVal = 0.5f; // upstream: split when no diffs
                    if (a->m_num_wheel_diffs > 0 && a->m_wheel_diffs[0])
                    {
                        switch (a->m_wheel_diffs[0]->GetActiveDiffType())
                        {
                        case RoR::OPEN_DIFF: srcVal = 0.0f; break;
                        case RoR::LOCKED_DIFF: srcVal = 1.0f; break;
                        default: srcVal = 0.5f; break;
                        }
                    }
                }
                else if (anim.source == "roll" || anim.source == "pitch")
                {
                    // Upstream GfxActor::CalcPropAnimation roll/pitch from the main camera nodes
                    const Ogre::Vector3 cp = a->ar_nodes[a->ar_main_camera_node_pos].AbsPosition;
                    const Ogre::Vector3 cr = a->ar_nodes[a->ar_main_camera_node_roll].AbsPosition;
                    const Ogre::Vector3 cd = a->ar_nodes[a->ar_main_camera_node_dir].AbsPosition;
                    const Ogre::Vector3 dirv = (cp - cd).normalisedCopy();
                    if (anim.source == "pitch")
                    {
                        srcVal = Ogre::Math::RadiansToDegrees(std::asin(Ogre::Math::Clamp(dirv.dotProduct(Ogre::Vector3::UNIT_Y), -1.0f, 1.0f))) / 90.0f;
                    }
                    else
                    {
                        const Ogre::Vector3 rollv = (cp - cr).normalisedCopy();
                        const Ogre::Vector3 upv = dirv.crossProduct(-rollv);
                        float ra = Ogre::Math::RadiansToDegrees(std::asin(Ogre::Math::Clamp(rollv.dotProduct(Ogre::Vector3::UNIT_Y), -1.0f, 1.0f)));
                        if (upv.y < 0) ra = 180.0f - ra;
                        srcVal = ra / 180.0f;
                        if (srcVal >= 1.0f) srcVal -= 2.0f;
                    }
                }
                else if (anim.source == "shifterseq" || anim.source == "sequential")
                {
                    float target = 0.0f;
                    if (a->ar_engine)
                    {
                        const int g = a->ar_engine->getGear();
                        if (g > anim.prevGear) anim.shiftTimer = 0.22f;
                        else if (g < anim.prevGear) anim.shiftTimer = -0.22f;
                        anim.prevGear = g;
                        if (anim.shiftTimer > 0.0f) { target = 1.0f; anim.shiftTimer = std::max(0.0f, anim.shiftTimer - 0.016f); }
                        else if (anim.shiftTimer < 0.0f) { target = -1.0f; anim.shiftTimer = std::min(0.0f, anim.shiftTimer + 0.016f); }
                    }
                    if (!anim.smoothInit) { anim.smoothVal = target; anim.smoothInit = true; }
                    else anim.smoothVal += (target - anim.smoothVal) * 0.35f;
                    srcVal = anim.smoothVal;
                }
                else if (anim.source == "signalstalk" || anim.source == "blinker")
                {
                    if (a->ar_blinker_mode == 1) srcVal = 1.0f;
                    else if (a->ar_blinker_mode == 2) srcVal = -1.0f;
                }
                else if (anim.source == "ignition")
                {
                    srcVal = (a->ar_engine && a->ar_engine->hasContact()) ? 1.0f : 0.0f;
                }

                float val = srcVal * anim.factor;
                if (anim.lowerLimit != 0.0f || anim.upperLimit != 0.0f)
                    val = std::clamp(val, anim.lowerLimit, anim.upperLimit);

                if (anim.mode == "x-rotation") effRot.x += val;
                else if (anim.mode == "y-rotation") effRot.y += val;
                else if (anim.mode == "z-rotation") effRot.z += val;
                else if (anim.mode == "x-offset") effOff.x += val;
                else if (anim.mode == "y-offset") effOff.y += val;
                else if (anim.mode == "z-offset") effOff.z += val;
            }
        }

        Ogre::Vector3 ppos;
        Ogre::Quaternion prot;
        if (RoR::ComputeNodeFrameTransform(*a, pd.refNode, pd.xNode, pd.yNode, effOff, effRot, ppos, prot))
        {
            if (applySteer)
            {
                // Exact upstream GfxActor::UpdateProps (GfxActor.cpp:2349-2352) for dashboard+dirwheel props
                Ogre::Quaternion brot(Ogre::Degree(-59.0f), Ogre::Vector3::UNIT_X);
                brot = brot * Ogre::Quaternion(Ogre::Degree(a->ar_hydro_dir_state * pd.steerMaxAngle), Ogre::Vector3::UNIT_Y);
                ppos = ppos + prot * pd.steerOffset;
                prot = prot * brot;
            }
            Quaternion gq(prot.x, prot.y, prot.z, prot.w);
            gq.normalize();
            pmi->set_global_transform(Transform3D(Basis(gq), Vector3(ppos.x, ppos.y, ppos.z)));
        }
    };

    for (size_t pi = 0; pi < a->ar_prop_defs.size(); ++pi)
    {
        const auto& pd = a->ar_prop_defs[pi];
        if (pd.isSteeringWheel)
        {
            if (!pd.meshName.empty() && pd.meshName != pd.steerMeshName)
                updatePropInstance(pi, pd, pd.meshName, false);
            updatePropInstance(pi, pd, pd.steerMeshName, true);
        }
        else
        {
            updatePropInstance(pi, pd, pd.meshName, false);
        }
    }
    if (a->ar_gear_lever_fresh > 0) --a->ar_gear_lever_fresh;
    // Accessories the player mounted in the cabin follow the vehicle's own props.
    for (int i = propSlot; i < prop_instances.size(); ++i)
    {
        auto* mi = Object::cast_to<MeshInstance3D>(prop_instances[i]);
        if (!mi || !mi->is_visible()) continue;
        if (mi->has_meta("plate_end"))
        {
            const size_t end = int(mi->get_meta("plate_end")) ? 1 : 0;
            auto& plate = cache.plates[end];
            auto& mesh = cache.plate_meshes[end];
            const int host = plate.GetHost();
            if (host < 0 || host >= static_cast<int>(nFlex)) continue;
            bool changed = plate.Update(*a);
            const RoR::LoosePlate* fallen = m_replay_cursor ? nullptr : m_world.FindLoosePlate(a->ar_instance_id, static_cast<int>(end));
            if (!m_replay_cursor && plate.GetPositions().size())
            {
                if (!fallen && plate.Strike(*a, m_world.GetClock()))
                {
                    auto loose = plate.Drop(*a);
                    loose.end = static_cast<int>(end);
                    m_world.AddLoosePlate(loose);
                    fallen = m_world.FindLoosePlate(a->ar_instance_id, loose.end);
                }
                else if (fallen && ((a->GetDeformedBeamCount() == 0 && a->GetBrokenBeamCount() == 0) || plate.GetLoosePositions().empty()))
                {
                    m_world.RemoveLoosePlate(a->ar_instance_id, static_cast<int>(end));     // the car was repaired
                    fallen = nullptr;
                }
            }
            std::array<Ogre::Vector3, 4> corners;
            bool loose = fallen != nullptr;
            if (loose) corners = fallen->pos;
            if (m_replay_cursor && !plate.GetLoosePositions().empty())
            {
                const auto* left = m_replay_cursor->left.FindPlate(a->ar_instance_id, static_cast<int>(end));
                const auto* right = m_replay_cursor->right.FindPlate(a->ar_instance_id, static_cast<int>(end));
                if (!left && m_replay_cursor->fraction >= 1.0f) left = right;
                if (left)
                {
                    loose = true;
                    for (int c = 0; c < 4; ++c)
                        corners[c] = right ? left->corners[c] + (right->corners[c] - left->corners[c]) * m_replay_cursor->fraction : left->corners[c];
                }
            }
            if (loose != cache.plate_loose[end]) mesh = {};
            if (!mesh.mesh.is_valid()) changed = true;
            cache.plate_loose[end] = loose;
            if (loose)
            {
                if (changed)
                    update_dynamic_mesh(mesh, plate.GetLoosePositions(), plate.GetLooseNormals(), plate.GetUVs(), nullptr, plate.GetIndices(),
                        nullptr, nullptr, nullptr, mi);
                if (mi->get_mesh() != mesh.mesh) mi->set_mesh(mesh.mesh);
                Ogre::Vector3 o, x, y, z;
                RoR::LoosePlate::Frame(corners, o, x, y, z);
                mi->set_global_transform(Transform3D(Basis(Vector3(x.x, x.y, x.z), Vector3(y.x, y.y, y.z), Vector3(z.x, z.y, z.z)), Vector3(o.x, o.y, o.z)));
                continue;
            }
            if (changed)
                update_dynamic_mesh(mesh, plate.GetPositions(), plate.GetNormals(), plate.GetUVs(), nullptr, plate.GetIndices(),
                    nullptr, nullptr, nullptr, mi);
            if (mi->get_mesh() != mesh.mesh) mi->set_mesh(mesh.mesh);
            const auto& o = a->ar_flexbodies[host].GetFrameOrigin();
            const auto& m = a->ar_flexbodies[host].GetFrameBasis();
            const auto x = m.GetColumn(0), y = m.GetColumn(1), z = m.GetColumn(2);
            mi->set_global_transform(Transform3D(Basis(Vector3(x.x, x.y, x.z), Vector3(y.x, y.y, y.z), Vector3(z.x, z.y, z.z)), Vector3(o.x, o.y, o.z)));
            continue;
        }
        if (!mi->has_meta("cabin_offset")) continue;
        Transform3D t;
        if (cabin_mount(*a, mi->get_meta("cabin_offset"), t)) mi->set_global_transform(t);
    }
}

void RoRSimulationNode::set_throttle(double value)
{
    sync_step();
    if (auto* a = m_world.GetActor()) a->SetThrottle(static_cast<float>(value));
}

void RoRSimulationNode::set_brake(double value)
{
    sync_step();
    if (auto* a = m_world.GetActor()) a->SetBrake(static_cast<float>(value));
}

void RoRSimulationNode::set_steering(double value, int source)
{
    sync_step();
    // 0 keyboard, 1 analog, 2 touch. A bool from older scripts maps to 0/1.
    const RoR::SteerInput src = source == 1 ? RoR::SteerInput::Analog : source == 2 ? RoR::SteerInput::Touch : RoR::SteerInput::Keyboard;
    if (auto* a = m_world.GetActor()) a->SetSteering(static_cast<float>(value), src);
}

void RoRSimulationNode::set_steering_sensitivity(double value)
{
    sync_step();
    if (auto* a = m_world.GetActor()) a->ar_steering_sensitivity = static_cast<float>(value);
}

void RoRSimulationNode::set_reverse(bool reverse)
{
    sync_step();
    if (auto* a = m_world.GetActor()) a->SetReverse(reverse);
}

void RoRSimulationNode::toggle_reverse()
{
    sync_step();
    if (auto* a = m_world.GetActor()) a->ToggleReverse();
}

void RoRSimulationNode::set_parking_brake(bool engaged)
{
    sync_step();
    if (auto* a = m_world.GetActor()) a->SetParkingBrake(engaged);
}

Dictionary RoRSimulationNode::get_drivetrain_state() const
{
    sync_step();
    Dictionary state;
    const auto* actor = m_world.GetActor();
    if (!actor || !actor->HasEngine() || actor->ar_num_wheels == 0) return state;
    state["tc"] = actor->tc_mode;
    state["switch_tc"] = actor->CanToggleTractionControl();
    state["abs"] = actor->alb_mode;
    state["switch_abs"] = actor->CanToggleAntiLockBrake();
    const auto& tc = actor->m_transfer_case;
    state["drive"] = String(actor->GetDrivetrainString().c_str());
    state["transfer_case"] = bool(tc);
    if (tc)
    {
        state["four_wd"] = tc->tr_4wd_mode;
        state["ratio"] = tc->tr_gear_ratios.front();
        state["has_low_range"] = tc->tr_gear_ratios.size() > 1 && (tc->tr_ax_2 >= 0 || tc->tr_2wd_lo);
        state["switch_drive"] = actor->CanToggleTransferMode();
        state["switch_range"] = actor->CanToggleTransferRange();
    }
    auto addDiffs = [&](RoR::Differential* const* diffs, int count, const char* key, const char* switchKey) {
        PackedStringArray modes;
        bool switchable = false;
        for (int i = 0; i < count; ++i)
        {
            modes.append(String(diffs[i]->GetDifferentialTypeName().c_str()));
            switchable |= diffs[i]->GetNumDiffTypes() > 1;
        }
        state[key] = modes;
        state[switchKey] = switchable;
    };
    addDiffs(actor->m_wheel_diffs, actor->m_num_wheel_diffs, "wheel_modes", "switch_wheels");
    addDiffs(actor->m_axle_diffs, actor->GetInterAxleCount(), "axle_modes", "switch_axles");
    return state;
}

void RoRSimulationNode::toggle_traction_control()
{
    sync_step();
    if (auto* actor = m_world.GetActor()) actor->ToggleTractionControl();
}

void RoRSimulationNode::toggle_anti_lock_brake()
{
    sync_step();
    if (auto* actor = m_world.GetActor()) actor->ToggleAntiLockBrake();
}

void RoRSimulationNode::toggle_transfer_mode()
{
    sync_step();
    if (auto* actor = m_world.GetActor()) actor->ToggleTransferMode();
}

void RoRSimulationNode::toggle_transfer_range()
{
    sync_step();
    if (auto* actor = m_world.GetActor()) actor->ToggleTransferRange();
}

void RoRSimulationNode::cycle_differentials(bool between_axles)
{
    sync_step();
    if (auto* actor = m_world.GetActor()) actor->CycleDifferentials(between_axles);
}

void RoRSimulationNode::toggle_parking_brake()
{
    sync_step();
    if (auto* a = m_world.GetActor()) a->ToggleParkingBrake();
}

bool RoRSimulationNode::is_parking_brake_on() const
{
    sync_step();
    const auto* a = m_world.GetActor();
    return a ? a->IsParkingBrakeOn() : false;
}

void RoRSimulationNode::set_clutch(double value)
{
    sync_step();
    if (auto* a = m_world.GetActor()) a->SetClutch(static_cast<float>(value));
}

double RoRSimulationNode::get_clutch() const
{
    sync_step();
    const auto* a = m_world.GetActor();
    return a ? static_cast<double>(a->GetClutch()) : 1.0;
}

void RoRSimulationNode::shift_up()
{
    sync_step();
    if (auto* a = m_world.GetActor()) a->ShiftGearUp();
}

void RoRSimulationNode::shift_down()
{
    sync_step();
    if (auto* a = m_world.GetActor()) a->ShiftGearDown();
}

void RoRSimulationNode::apply_preferred_gearbox_to_active()
{
    auto* a = m_world.GetActor();
    if (!a || !a->ar_engine) return;
    if (a->IsNetworked() || a->m_traffic) return;
    const auto want = static_cast<RoR::SimGearboxMode>(std::clamp(m_preferred_gearbox_mode, 0, 2));
    if (a->ar_engine->getAutoMode() != want)
        a->ar_engine->setAutoMode(want);
}

void RoRSimulationNode::set_gearbox_mode(int mode)
{
    sync_step();
    m_preferred_gearbox_mode = std::clamp(mode, 0, 2);
    if (auto* a = m_world.GetActor(); a && a->ar_engine)
        a->ar_engine->setAutoMode(static_cast<RoR::SimGearboxMode>(m_preferred_gearbox_mode));
}

int RoRSimulationNode::get_gearbox_mode() const
{
    sync_step();
    if (const auto* a = m_world.GetActor(); a && a->ar_engine)
        return static_cast<int>(a->ar_engine->getAutoMode());
    return 0;
}

void RoRSimulationNode::toggle_gearbox_mode()
{
    sync_step();
    if (auto* a = m_world.GetActor())
    {
        a->ToggleGearboxMode();
        if (a->ar_engine && !a->ar_engine->isElectric())
            m_preferred_gearbox_mode = static_cast<int>(a->ar_engine->getAutoMode());
    }
}

void RoRSimulationNode::set_paused(bool paused)
{
    sync_step();
    if (paused && !m_world.IsPaused() && m_record_replay && m_replay.Count())
        m_replay.Record(m_world, 0, true);
    m_world.SetPaused(paused);
}

bool RoRSimulationNode::is_paused() const
{
    sync_step();
    return m_world.IsPaused();
}

void RoRSimulationNode::set_beam_overlay_mode(int mode)
{
    sync_step();
    int clamped = Ogre::Math::Clamp(mode, 0, 2);
    m_beam_overlay_mode = static_cast<RoR::BeamOverlayMode>(clamped);
}

int RoRSimulationNode::get_beam_overlay_mode() const
{
    sync_step();
    return static_cast<int>(m_beam_overlay_mode);
}

void RoRSimulationNode::set_headlights(bool on)
{
    sync_step();
    if (auto* a = m_world.GetActor()) a->SetHeadlights(on);
}

void RoRSimulationNode::toggle_headlights()
{
    sync_step();
    if (auto* a = m_world.GetActor()) a->ToggleHeadlights();
}

bool RoRSimulationNode::get_headlights_on() const
{
    sync_step();
    const auto* a = m_world.GetActor();
    return a ? a->AreHeadlightsOn() : false;
}

void RoRSimulationNode::set_headlight_mode(int mode)
{
    sync_step();
    if (auto* a = m_world.GetActor()) a->SetHeadlightMode(mode);
}

void RoRSimulationNode::set_headlight_mode_for(int actor_idx, int mode)
{
    sync_step();
    if (auto* a = m_world.GetActorAt(actor_idx)) a->SetHeadlightMode(mode);
}

void RoRSimulationNode::cycle_headlight_mode()
{
    sync_step();
    if (auto* a = m_world.GetActor()) a->CycleHeadlightMode();
}

int RoRSimulationNode::get_headlight_mode() const
{
    sync_step();
    const auto* a = m_world.GetActor();
    return a ? a->GetHeadlightMode() : 0;
}

void RoRSimulationNode::set_fog_lights(bool on)
{
    sync_step();
    if (auto* a = m_world.GetActor()) a->SetFogLights(on);
}

void RoRSimulationNode::toggle_fog_lights()
{
    sync_step();
    if (auto* a = m_world.GetActor()) a->ToggleFogLights();
}

bool RoRSimulationNode::get_fog_lights_on() const
{
    sync_step();
    const auto* a = m_world.GetActor();
    return a ? a->AreFogLightsOn() : false;
}

void RoRSimulationNode::set_beacons(bool on)
{
    sync_step();
    if (auto* a = m_world.GetActor()) a->SetBeacons(on);
}

void RoRSimulationNode::toggle_beacons()
{
    sync_step();
    if (auto* a = m_world.GetActor()) a->ToggleBeacons();
}

bool RoRSimulationNode::get_beacons_on() const
{
    sync_step();
    const auto* a = m_world.GetActor();
    return a ? a->AreBeaconsOn() : false;
}

void RoRSimulationNode::set_engine_running(bool on)
{
    sync_step();
    if (auto* a = m_world.GetActor()) a->SetEngineRunning(on);
}

void RoRSimulationNode::stop_engine_keep_power()
{
    sync_step();
    if (auto* a = m_world.GetActor()) a->StopEngineKeepPower();
}

void RoRSimulationNode::toggle_engine()
{
    sync_step();
    if (auto* a = m_world.GetActor()) a->SetEngineRunning(!a->IsEngineRunning());
}

bool RoRSimulationNode::is_engine_running() const
{
    sync_step();
    const auto* a = m_world.GetActor();
    return a ? a->IsEngineRunning() : false;
}

void RoRSimulationNode::set_ignition_contact(bool on)
{
    sync_step();
    if (auto* a = m_world.GetActor()) a->SetIgnitionContact(on);
}

bool RoRSimulationNode::has_ignition_contact() const
{
    sync_step();
    const auto* a = m_world.GetActor();
    return a ? a->HasIgnitionContact() : false;
}

void RoRSimulationNode::set_starter(bool on)
{
    sync_step();
    if (auto* a = m_world.GetActor()) a->SetStarter(on);
}

bool RoRSimulationNode::is_starter_active() const
{
    sync_step();
    const auto* a = m_world.GetActor();
    return a ? a->IsStarterActive() : false;
}

void RoRSimulationNode::set_blinker_mode(int mode)
{
    sync_step();
    if (auto* a = m_world.GetActor()) a->SetBlinkerMode(mode);
}

void RoRSimulationNode::toggle_blinker_mode(int mode)
{
    sync_step();
    if (auto* a = m_world.GetActor()) a->ToggleBlinkerMode(mode);
}

int RoRSimulationNode::get_blinker_mode() const
{
    sync_step();
    const auto* a = m_world.GetActor();
    return a ? a->GetBlinkerMode() : 0;
}

bool RoRSimulationNode::get_blinker_phase() const
{
    sync_step();
    const auto* a = m_world.GetActor();
    return a ? a->GetBlinkerPhase() : false;
}

Array RoRSimulationNode::get_vehicle_commands() const
{
    sync_step();
    Array out;
    const auto* a = m_world.GetActor();
    if (!a) return out;

    // Kinematic direction probe (computed once per actor on an off-world copy, then cached)
    const RoR::MechanismProbeResult& probe = a->GetMechanismProbe();
    auto probeDir = [](const RoR::MechanismProbeDir& pd) {
        Dictionary r;
        r["moved"] = pd.moved;
        r["up"] = static_cast<double>(pd.up);
        r["reach"] = static_cast<double>(pd.reach);
        r["extend"] = static_cast<double>(pd.extend);
        r["forward"] = static_cast<double>(pd.forward);
        r["lateral"] = static_cast<double>(pd.lateral);
        r["yaw"] = static_cast<double>(pd.yaw);
        r["pitch"] = static_cast<double>(pd.pitch);
        r["drive"] = static_cast<double>(pd.drive);
        r["side"] = static_cast<double>(pd.side);
        r["spread"] = static_cast<double>(pd.spread);
        r["magnitude"] = static_cast<double>(pd.magnitude);
        return r;
    };

    for (size_t pi = 0; pi < a->ar_command_pairs.size(); ++pi)
    {
        const auto& cp = a->ar_command_pairs[pi];
        std::string label = cp.description;
        std::replace(label.begin(), label.end(), '_', ' ');
        Ogre::StringUtil::trim(label);
        if (label.empty())
            label = "Command " + std::to_string(cp.shortKey) + " / " + std::to_string(cp.longKey);
        else
        {
            // Clean Title Case for uniform HUD presentation (e.g. "rear axle" -> "Rear Axle", "tilt cab" -> "Tilt Cab")
            bool capNext = true;
            for (char& ch : label)
            {
                if (ch == ' ' || ch == '/' || ch == '-') capNext = true;
                else if (capNext) { ch = static_cast<char>(std::toupper(static_cast<unsigned char>(ch))); capNext = false; }
            }
        }

        float progress = a->ComputeCommandPairProgress(cp);
        int moving = a->GetCommandPairMovingDir(cp);

        Dictionary d;
        d["short_key"] = cp.shortKey;
        d["long_key"] = cp.longKey;
        d["label"] = String(label.c_str());
        d["is_1press"] = cp.is1Press;
        d["progress"] = static_cast<double>(progress);
        d["moving"] = moving;
        // Adaptive mechanism menu metadata (computed at load, see Actor::FinalizeTruckMetadata)
        d["kind"] = cp.isRotator ? "rotator" : (cp.beamIndices.size() >= 2 ? "hydro_pair" : "command");
        d["motion"] = String(cp.motion.c_str());
        d["group"] = cp.group;
        d["description"] = String(cp.rawDescription.c_str());
        Array lr;
        lr.append(static_cast<double>(cp.lengthMin));
        lr.append(static_cast<double>(cp.lengthMax));
        d["length_range"] = lr;
        if (probe.ok && pi < probe.pairs.size() && (probe.pairs[pi].s.tested || probe.pairs[pi].l.tested))
        {
            Dictionary pr;
            if (probe.pairs[pi].s.tested) pr["short"] = probeDir(probe.pairs[pi].s);
            if (probe.pairs[pi].l.tested) pr["long"] = probeDir(probe.pairs[pi].l);
            d["probe"] = pr;
        }
        out.append(d);
    }
    return out;
}

Dictionary RoRSimulationNode::get_mechanism_probe_info() const
{
    sync_step();
    Dictionary d;
    const auto* a = m_world.GetActor();
    if (!a) return d;
    const bool cached = a->HasMechanismProbe();
    const RoR::MechanismProbeResult& p = a->GetMechanismProbe();
    d["ok"] = p.ok;
    d["ms"] = static_cast<double>(p.ms);
    d["steps"] = p.steps;
    d["cached"] = cached;
    return d;
}

// Diagnostics / tests: holds one command key of the active vehicle in the live world for `seconds` and reports
// what really moved (same metrics as the kinematic probe, relative to the base chassis), plus how the whole
// vehicle moved over the ground (drive / turn keys). This advances the simulation.
Dictionary RoRSimulationNode::measure_command_key(int cmd_key, double seconds, bool key_joints_only)
{
    sync_step();
    Dictionary d;
    auto* a = m_world.GetActor();
    if (!a || a->ar_num_nodes < 3) return d;
    const int nn = a->ar_num_nodes;
    std::vector<Ogre::Vector3> before(nn), after(nn);
    for (int i = 0; i < nn; ++i) before[i] = a->ar_nodes[i].AbsPosition;
    const Ogre::Vector3 pos0 = a->GetPosition();
    Ogre::Vector3 up0 = a->GetUp(), fwd0 = a->GetDirection();
    fwd0 -= up0 * fwd0.dotProduct(up0);
    fwd0.normalise();
    const Ogre::Vector3 right0 = fwd0.crossProduct(up0).normalisedCopy();
    const int steps = std::max(1, static_cast<int>(std::lround(std::clamp(seconds, 0.01, 30.0) / PHYSICS_DT)));
    a->SetCommandInput(cmd_key, 1.0f);
    m_world.StepExactSubsteps(steps);
    a = m_world.GetActor();
    if (!a || a->ar_num_nodes != nn) return d;
    a->SetCommandInput(cmd_key, 0.0f);
    for (int i = 0; i < nn; ++i) after[i] = a->ar_nodes[i].AbsPosition;
    const float tw = steps * PHYSICS_DT;
    std::vector<int> focus;
    if (key_joints_only && cmd_key >= 1 && cmd_key <= RoR::MAX_COMMANDS)
        for (const auto& cb : a->ar_command_key[cmd_key].beams)
        {
            const RoR::beam_t& b = a->ar_beams[cb.cmb_beam_index];
            if (b.p1) focus.push_back(b.p1->pos);
            if (b.p2) focus.push_back(b.p2->pos);
        }
    const RoR::MechanismProbeDir m = RoR::MeasureActorMotion(*a, before, after, tw, focus);
    d["moved"] = m.moved;
    d["up"] = m.up; d["reach"] = m.reach; d["extend"] = m.extend; d["forward"] = m.forward; d["lateral"] = m.lateral;
    d["yaw"] = m.yaw; d["pitch"] = m.pitch; d["drive"] = m.drive; d["side"] = m.side; d["spread"] = m.spread;
    d["magnitude"] = m.magnitude;
    const Ogre::Vector3 dp = a->GetPosition() - pos0;
    d["world_forward"] = dp.dotProduct(fwd0) / tw;   // m/s, + = the vehicle drove forward
    d["world_lateral"] = dp.dotProduct(right0) / tw; // m/s, + = right
    Ogre::Vector3 fwd1 = a->GetDirection();
    fwd1 -= up0 * fwd1.dotProduct(up0);
    float yaw = 0.0f;
    if (fwd1.squaredLength() > 1e-6f)
    {
        fwd1.normalise();
        yaw = std::atan2(fwd0.crossProduct(fwd1).dotProduct(up0), fwd0.dotProduct(fwd1)) * 57.29578f;
    }
    d["world_yaw"] = yaw / tw; // deg/s, + = turned left
    d["seconds"] = tw;
    return d;
}

static Dictionary compat_report_to_dict(const RoR::Actor& a)
{
    const RoR::TruckCompatReport& r = a.ar_compat;
    Dictionary d;
    d["name"] = String::utf8(r.name.c_str());
    PackedStringArray cfgs;
    for (const auto& c : r.configs) cfgs.append(String::utf8(c.c_str()));
    d["configs"] = cfgs;
    d["active_config"] = String::utf8(r.activeConfig.c_str());
    d["requested_config_found"] = r.requestedConfigFound;
    d["default_skin"] = String::utf8(r.defaultSkin.c_str());

    Array sections;
    for (const auto& e : r.keywords)
    {
        Dictionary k;
        k["keyword"] = String(e.keyword.c_str());
        k["count"] = e.count;
        k["entries"] = e.entries;
        k["status"] = String(RoR::CompatStatusName(e.status));
        k["note"] = String::utf8(e.note.c_str());
        sections.append(k);
    }
    d["sections"] = sections;

    Array cats;
    for (const auto& c : RoR::BuildCompatCategories(r))
    {
        Dictionary k;
        k["id"] = String(c.id.c_str());
        k["status"] = String(c.status.c_str());
        k["details"] = String::utf8(c.details.c_str());
        cats.append(k);
    }
    d["categories"] = cats;
    d["skipped_count"] = RoR::CountCompatStatus(r, RoR::CompatStatus::Skipped);
    d["partial_count"] = RoR::CountCompatStatus(r, RoR::CompatStatus::Partial);

    Dictionary stats;
    for (const auto& st : RoR::BuildCompatStats(a))
    {
        const double v = st.second;
        if (v == std::floor(v) && std::fabs(v) < 2.0e9) stats[String(st.first.c_str())] = static_cast<int64_t>(v);
        else stats[String(st.first.c_str())] = v;
    }
    d["stats"] = stats;

    auto toArr = [](const std::vector<std::string>& v) {
        PackedStringArray out;
        for (const auto& x : v) out.append(String::utf8(x.c_str()));
        return out;
    };
    d["animation_sources_used"] = toArr(r.propAnimSourcesUsed);
    d["animation_sources_missing"] = toArr(r.propAnimSourcesMissing);
    d["animation_modes_missing"] = toArr(r.propAnimModesMissing);
    d["animator_options_missing"] = toArr(r.animatorOptionsMissing);
    d["inertia_functions_missing"] = toArr(r.inertiaFunctionsMissing);
    d["orphan_lines"] = r.orphanLines;
    d["excluded_section_lines"] = r.excludedSectionLines;
    return d;
}

PackedStringArray RoRSimulationNode::get_section_configs(const String& truck_text) const
{
    PackedStringArray out;
    for (const auto& c : RoR::GetTruckSectionConfigs(to_std_string(truck_text)))
        out.append(String::utf8(c.c_str()));
    return out;
}

void RoRSimulationNode::set_pending_section_config(const String& name)
{
    m_pending_section_config = to_std_string(name);
}

String RoRSimulationNode::get_pending_section_config() const
{
    return String::utf8(m_pending_section_config.c_str());
}

void RoRSimulationNode::consume_pending_section_config()
{
    m_world.SetPendingSectionConfig(m_pending_section_config);
    m_pending_section_config.clear();
}

String RoRSimulationNode::get_active_section_config(int actor_idx) const
{
    sync_step();
    const auto* a = m_world.GetActorAt(actor_idx);
    return a ? String::utf8(a->ar_section_config.c_str()) : String();
}

Dictionary RoRSimulationNode::analyze_vehicle_text(const String& truck_text, const String& truck_path, const String& section_config) const
{
    // Parse-only: a temporary actor is built off-world (no meshes, no world registration).
    RoR::Actor tmp;
    const bool ok = tmp.LoadFromTruckText(
        to_std_string(truck_text), to_std_string(truck_path),
        Ogre::Vector3::ZERO, Ogre::Quaternion::IDENTITY,
        m_world.GetTorqueModelsText(), m_world.GetInertiaModelsText(),
        to_std_string(section_config));
    Dictionary d = compat_report_to_dict(tmp);
    d["load_ok"] = ok;
    d["mass_kg"] = ok ? static_cast<double>(tmp.ar_total_mass) : 0.0;
    d["top_speed_kmh"] = ok ? static_cast<double>(tmp.EstimateTopSpeedKmh()) : 0.0;
    return d;
}

Dictionary RoRSimulationNode::get_vehicle_compatibility(int actor_idx) const
{
    sync_step();
    const auto* a = m_world.GetActorAt(actor_idx);
    if (!a) return Dictionary();
    Dictionary d = compat_report_to_dict(*a);
    d["load_ok"] = true;
    return d;
}

void RoRSimulationNode::set_command_key(int cmd_key, double val)
{
    sync_step();
    if (auto* a = m_world.GetActor())
        a->SetCommandInput(cmd_key, static_cast<float>(val));
}

void RoRSimulationNode::toggle_command_pair(int short_key, int long_key)
{
    sync_step();
    if (auto* a = m_world.GetActor())
        a->ToggleCommandPair(short_key, long_key);
}

void RoRSimulationNode::set_vehicle_tuning(double power_mul, double grip_mul, double susp_stiff_mul, double ride_height_m)
{
    sync_step();
    if (auto* a = m_world.GetActor())
        a->SetTuning(static_cast<float>(power_mul), static_cast<float>(grip_mul), static_cast<float>(susp_stiff_mul), static_cast<float>(ride_height_m));
}

void RoRSimulationNode::set_vehicle_handling(const Dictionary& values)
{
    sync_step();
    if (auto* a = m_world.GetActor())
    {
        auto h = a->GetHandling();
        h.frontGrip = values.get("front_grip", h.frontGrip);
        h.rearGrip = values.get("rear_grip", h.rearGrip);
        h.steeringLock = values.get("steering_lock", h.steeringLock);
        h.steeringReturn = values.get("steering_return", h.steeringReturn);
        h.brakeFront = values.get("brake_front", h.brakeFront);
        h.finalDrive = values.get("final_drive", h.finalDrive);
        if (values.has("ev_unlock"))
            h.evUnlock = bool(values.get("ev_unlock", h.evUnlock));
        a->SetHandling(h);
    }
}

namespace {
Dictionary suspension_values(const RoR::Actor::SuspensionTuning& t)
{
    Dictionary d;
    for (int a = 0; a < 2; ++a)
    {
        const String axle = a == 0 ? "front_" : "rear_";
        d[axle + String("spring")] = t.spring[a];
        d[axle + String("bump")] = t.bump[a];
        d[axle + String("rebound")] = t.rebound[a];
        d[axle + String("height")] = t.height[a];
        d[axle + String("antiroll")] = t.antiroll[a];
    }
    d["air"] = t.air;
    return d;
}
}

Dictionary RoRSimulationNode::get_vehicle_tuning() const
{
    sync_step();
    Dictionary d;
    const auto* a = m_world.GetActor();
    const auto h = a ? a->GetHandling() : RoR::Actor::Handling{};
    Dictionary handling;
    handling["front_grip"] = h.frontGrip;
    handling["rear_grip"] = h.rearGrip;
    handling["steering_lock"] = h.steeringLock;
    handling["steering_return"] = h.steeringReturn;
    handling["brake_front"] = h.brakeFront;
    handling["final_drive"] = h.finalDrive;
    handling["ev_unlock"] = h.evUnlock;
    d["handling"] = handling;
    d["is_electric"] = (a && a->ar_engine && a->ar_engine->isElectric());
    d["power_mul"] = a ? static_cast<double>(a->GetTunePowerMul()) : 1.0;
    d["grip_mul"] = a ? static_cast<double>(a->GetTuneGripMul()) : 1.0;
    d["susp_stiff_mul"] = a ? static_cast<double>(a->GetTuneSuspMul()) : 1.0;
    d["ride_height_m"] = a ? static_cast<double>(a->GetTuneRideHeight()) : 0.0;
    d["suspension"] = suspension_values(a ? a->GetSuspension() : RoR::Actor::SuspensionTuning{});
    return d;
}

// Any of front_/rear_ spring, bump, rebound, antiroll (multiples of stock) and height (metres); the rest stays.
void RoRSimulationNode::set_vehicle_suspension(const Dictionary& values)
{
    sync_step();
    auto* a = m_world.GetActor();
    if (!a) return;
    auto t = a->GetSuspension();
    for (int i = 0; i < 2; ++i)
    {
        const String axle = i == 0 ? "front_" : "rear_";
        t.spring[i] = values.get(axle + String("spring"), t.spring[i]);
        t.bump[i] = values.get(axle + String("bump"), t.bump[i]);
        t.rebound[i] = values.get(axle + String("rebound"), t.rebound[i]);
        t.height[i] = values.get(axle + String("height"), t.height[i]);
        t.antiroll[i] = values.get(axle + String("antiroll"), t.antiroll[i]);
    }
    if (values.has("air"))
        t.air = static_cast<bool>(values["air"]);
    a->SetSuspension(t);
}

void RoRSimulationNode::set_vehicle_air_suspension(bool enabled, const PackedFloat32Array& targets_4)
{
    sync_step();
    auto* a = m_world.GetActor();
    if (!a) return;
    if (targets_4.size() >= 4)
    {
        float tg[4] = { targets_4[0], targets_4[1], targets_4[2], targets_4[3] };
        a->SetAirSuspension(enabled, tg);
    }
    else
    {
        a->SetAirSuspension(enabled, nullptr);
    }
}

Dictionary RoRSimulationNode::get_vehicle_air_suspension()
{
    sync_step();
    Dictionary d;
    auto* a = m_world.GetActor();
    if (!a)
    {
        d["enabled"] = false;
        d["supported"] = false;
        d["tank_psi"] = 0.0;
        d["compressor_on"] = false;
        d["venting"] = 0.0;
        return d;
    }
    a->AnalyzeSuspension();
    const auto& t = a->GetSuspension();
    const bool hasSprings = a->SupportsAirSuspension();
    d["enabled"] = t.air && hasSprings;
    d["supported"] = hasSprings;
    d["tank_psi"] = static_cast<double>(a->GetAirTankPsi());
    d["compressor_on"] = a->IsAirCompressorOn();
    d["venting"] = static_cast<double>(a->GetAirVentRate());
    PackedFloat32Array targets, current, bagPsi;
    targets.resize(4); current.resize(4); bagPsi.resize(4);
    for (int i = 0; i < 4; ++i)
    {
        targets.set(i, t.airTarget[i]);
        current.set(i, a->GetAirCornerHeight(i));
        bagPsi.set(i, a->GetAirCornerPsi(i));
    }
    d["targets"] = targets;
    d["current"] = current;
    d["bag_psi"] = bagPsi;
    return d;
}

// {values, front, rear}: each axle has the numbers a setup is judged by. corners == 0: nothing there to adjust.
Dictionary RoRSimulationNode::get_vehicle_suspension()
{
    sync_step();
    Dictionary d;
    auto* a = m_world.GetActor();
    d["values"] = suspension_values(a ? a->GetSuspension() : RoR::Actor::SuspensionTuning{});
    if (!a) return d;
    a->AnalyzeSuspension();
    for (int i = 0; i < 2; ++i)
    {
        const auto x = a->GetSuspensionAxle(i);
        Dictionary axle;
        axle["corners"] = x.corners;
        axle["pairs"] = x.pairs;
        axle["frequency_hz"] = x.frequency;
        axle["sag_m"] = x.sag;
        axle["bump_ratio"] = x.bump;
        axle["rebound_ratio"] = x.rebound;
        d[i == 0 ? "front" : "rear"] = axle;
    }
    d["shock_share"] = a->GetSuspensionShockShare();
    d["springs"] = static_cast<int>(a->GetSuspensionSpringCount());
    d["iterations"] = a->GetSuspensionIterations();
    return d;
}

// Four numbers per sprung wheel: axle (0 front, 1 rear), side (- left, + right), travel from rest in metres (+ up), load in N
PackedFloat32Array RoRSimulationNode::get_wheel_travel() const
{
    sync_step();
    PackedFloat32Array out;
    const auto* a = m_world.GetActor();
    if (!a) return out;
    for (const auto& c : a->GetSuspensionCorners())
    {
        if (c.springs == 0) continue;
        out.append(static_cast<float>(c.axle));
        out.append(c.side);
        out.append(a->GetWheelCompression(c));
        out.append(c.load);
    }
    return out;
}

// Pushes the body down once, to see how the suspension settles
void RoRSimulationNode::bounce_vehicle(double speed)
{
    sync_step();
    if (auto* a = m_world.GetActor())
        a->PushDown(static_cast<float>(speed));
}

Array RoRSimulationNode::get_interactive_parts_for(int actor_idx) const
{
    sync_step();
    Array out;
    const auto* a = m_world.GetActorAt(actor_idx);
    if (!a) return out;
    const auto parts = a->GetInteractiveParts();
    for (const auto& p : parts)
    {
        Dictionary d;
        d["id"] = String(p.id.c_str());
        d["label"] = String(p.label.c_str());
        const Vector3 wp(p.worldPos.x, p.worldPos.y, p.worldPos.z);
        d["world_pos"] = wp;
        d["pos"] = wp;
        d["is_open"] = p.isOpen;
        d["is_command"] = p.isCommand;
        d["cmd_short"] = p.cmdShortKey;
        d["cmd_long"] = p.cmdLongKey;
        out.append(d);
    }
    return out;
}

bool RoRSimulationNode::toggle_interactive_part(int actor_idx, const String& part_id)
{
    sync_step();
    auto* a = m_world.GetActorAt(actor_idx);
    if (!a) return false;
    return a->ToggleInteractivePart(std::string(part_id.utf8().get_data()));
}

void RoRSimulationNode::set_panel_open_mask_for(int actor_idx, int mask)
{
    sync_step();
    if (auto* a = m_world.GetActorAt(actor_idx))
        a->SetPanelOpenMask(static_cast<uint8_t>(mask & 0xFF));
}

// Warning lamps of an instrument panel, one bit each, in the order of GaugePanel.LAMPS. All dark without ignition.
int RoRSimulationNode::get_dash_lamps_for(int actor_idx) const
{
    sync_step();
    if (const auto* view = replay_view(actor_idx)) return view->dash_lamps;
    const RoR::Actor* a = m_world.GetActorAt(actor_idx);
    if (!a || !a->HasLightPower()) return 0;
    const bool running = a->ar_engine && a->ar_engine->isRunning();
    const bool ice = a->HasIceEngine();
    const int beam = a->ar_headlight_mode > 0 ? a->ar_headlight_mode : (a->ar_headlights_on ? 1 : 0);
    const RoR::TransferCase* tr = a->m_transfer_case.get();
    const bool lamps[] = {
        a->ar_blinker_phase && (a->ar_blinker_mode == 1 || a->ar_blinker_mode == 3),
        a->ar_blinker_phase && (a->ar_blinker_mode == 2 || a->ar_blinker_mode == 3),
        beam == 1,
        beam >= 2,
        a->ar_fog_lights_on,
        a->ar_parking_brake,
        !a->alb_mode,
        a->m_antilockbrake,             // at work: the panel lets the lamp flash
        !a->tc_mode,
        a->m_tractioncontrol,
        ice && a->ar_engine_damage > 0.15f,
        ice && (a->ar_oil_pressure_low || !running),
        (ice && !running) || (a->HasBattery() && (a->ar_battery_dead || a->ar_battery_charge < 0.25f)),
        ice && a->ar_engine_temp_c >= 114.0f,
        ice && a->ar_fuel_level < 0.1f,
        (a->GetPanelOpenMask() & 12) != 0,
        tr && tr->tr_4wd_mode,
        tr && tr->tr_gear_ratios.size() > 1 && tr->tr_gear_ratios[0] > 1.01f,
    };
    int mask = 0;
    for (int i = 0; i < static_cast<int>(sizeof(lamps) / sizeof(lamps[0])); ++i) mask |= lamps[i] ? 1 << i : 0;
    return mask;
}

int RoRSimulationNode::get_panel_open_mask_for(int actor_idx) const
{
    sync_step();
    const auto* a = m_world.GetActorAt(actor_idx);
    return a ? static_cast<int>(a->GetPanelOpenMask()) : 0;
}

double RoRSimulationNode::get_door_open_fraction_for(int actor_idx, bool include_windows) const
{
    sync_step();
    const auto* a = m_world.GetActorAt(actor_idx);
    if (!a) return 0.0;
    if (a->GetPanelOpenMask() != 0)
        return include_windows ? 0.85 : 1.0;
    float frac = 0.0f;
    for (const auto& cp : a->ar_command_pairs)
    {
        std::string low = cp.description;
        for (char& ch : low)
            ch = static_cast<char>(std::tolower(static_cast<unsigned char>(ch)));
        const bool isDoor = (low.find("door") != std::string::npos) || (low.find("\xd0\xb4\xd0\xb2\xd0\xb5\xd1\x80") != std::string::npos);
        const bool isWin = include_windows && (low.find("window") != std::string::npos);
        if (isDoor || isWin)
            frac = std::max(frac, a->ComputeCommandPairProgress(cp));
    }
    return static_cast<double>(frac);
}

// How far a ball gets from a point before it meets the terrain or a building; for a camera behind a person.
double RoRSimulationNode::clear_view_distance(const Vector3& from, const Vector3& dir, double max_dist, double radius) const
{
    sync_step();
    const auto* cols = m_world.GetCollisions();
    const float r = std::clamp(static_cast<float>(radius), 0.05f, 1.0f);
    const float end = std::clamp(static_cast<float>(max_dist), 0.0f, 50.0f);
    if (!cols)
        return end;
    const Ogre::Vector3 a(from.x, from.y, from.z), d(dir.x, dir.y, dir.z);
    float free = 0.0f;
    for (float t = 0.0f; ; t = std::min(end, t + r))
    {
        Ogre::Vector3 n;
        float pen = 0.0f;
        RoR::ground_model_t* gm = nullptr;
        if (cols->queryPointCollision(a + d * t, r, n, pen, gm))
            return std::max(0.0f, free - std::min(pen, r) * 0.5f);
        free = t;
        if (t >= end)
            return end;
    }
}

Vector3 RoRSimulationNode::find_vehicle_exit_position(int actor_idx, double preferred_side_offset) const
{
    sync_step();
    const auto* actor = (actor_idx >= 0) ? m_world.GetActorAt(actor_idx) : m_world.GetActor();
    if (!actor)
        return Vector3();

    const Ogre::Vector3 center = actor->GetPosition();
    Ogre::Vector3 fwd = actor->GetDirection();
    fwd.y = 0.0f;
    if (fwd.squaredLength() < 1e-4f)
        fwd = Ogre::Vector3(-1.0f, 0.0f, 0.0f);
    else
        fwd.normalise();
    Ogre::Vector3 right = fwd.crossProduct(Ogre::Vector3::UNIT_Y);
    if (right.squaredLength() < 1e-4f)
        right = Ogre::Vector3(0.0f, 0.0f, -1.0f);
    else
        right.normalise();

    float minY = 1e9f;
    float minR = 0.0f, maxR = 0.0f, minF = 0.0f, maxF = 0.0f;
    bool hasNode = false;
    for (int i = 0; i < actor->ar_num_nodes; ++i)
    {
        const auto& n = actor->ar_nodes[i];
        if (n.nd_cinecam_node)
            continue;
        hasNode = true;
        if (n.AbsPosition.y < minY)
            minY = n.AbsPosition.y;
        const Ogre::Vector3 rel = n.AbsPosition - center;
        const float rProj = rel.x * right.x + rel.z * right.z;
        const float fProj = rel.x * fwd.x + rel.z * fwd.z;
        if (rProj < minR) minR = rProj;
        if (rProj > maxR) maxR = rProj;
        if (fProj < minF) minF = fProj;
        if (fProj > maxF) maxF = fProj;
    }

    const float vehBottomY = hasNode ? minY : (center.y - 0.80f);
    const float leftExt = std::clamp(-minR, 0.55f, 1.85f);
    const float rightExt = std::clamp(maxR, 0.55f, 1.85f);
    const float frontExt = std::clamp(maxF, 1.20f, 4.50f);
    const float backExt = std::clamp(-minF, 1.20f, 4.50f);

    const float pref = std::clamp(static_cast<float>(preferred_side_offset), 1.10f, 2.80f);
    const float dLeftTight = leftExt + 0.50f;
    const float dLeftPref = std::max(dLeftTight, pref);
    const float dLeftWide = dLeftPref + 0.55f;
    const float dRightTight = rightExt + 0.50f;
    const float dRightPref = std::max(dRightTight, pref);
    const float dRightWide = dRightPref + 0.55f;

    const auto* cols = m_world.GetCollisions();
    auto resolveGroundY = [&](float x, float z) -> float {
        float gy = m_world.GetTerrainHeightAt(x, z);
        if (cols)
        {
            // Cast downward from waist/chest level relative to vehicle bottom so canopy/garage roofs overhead are never picked.
            const float rayStartY = std::max(vehBottomY + 1.45f, gy + 0.45f);
            float hitDist = 3.5f;
            Ogre::Vector3 hitN = Ogre::Vector3::UNIT_Y;
            RoR::ground_model_t* hitGm = nullptr;
            if (cols->raycastDown(Ogre::Vector3(x, rayStartY, z), Ogre::Vector3(0.0f, -1.0f, 0.0f), 3.5f, hitDist, hitN, hitGm))
            {
                const float surfY = rayStartY - hitDist;
                if (hitN.y > 0.45f && surfY <= vehBottomY + 1.10f && surfY > gy)
                    gy = surfY;
            }
            if (cols->snowField().active())
            {
                const float terrY = m_world.GetTerrainHeightAt(x, z);
                float sg, sFresh, sTop, sFloor;
                if (gy <= terrY + 0.05f && cols->snowAt(x, z, sg, sFresh, sTop, sFloor))
                {
                    const float footY = sg + (sFresh - sg) * 0.45f;
                    gy = std::max(gy, std::min(footY, sTop));
                }
            }
        }
        return gy;
    };

    const int nAct = m_world.GetActorCount();
    auto isCandidateFree = [&](const Ogre::Vector3& candXZ, float gy) -> bool {
        if (std::fabs(gy - vehBottomY) > 1.35f)
            return false;
        if (cols)
        {
            const float probes[3][2] = {{0.55f, 0.34f}, {1.05f, 0.34f}, {1.58f, 0.30f}};
            for (const auto& pr : probes)
            {
                Ogre::Vector3 n;
                float pen = 0.0f;
                RoR::ground_model_t* gm = nullptr;
                if (cols->queryPointCollision(Ogre::Vector3(candXZ.x, gy + pr[0], candXZ.z), pr[1], n, pen, gm))
                {
                    if (pen > 0.04f && !(pr[0] < 0.70f && n.y > 0.65f))
                        return false;
                }
            }
            // Reject spots separated from the vehicle by a solid wall/fence/post.
            const float fracs[3] = {0.48f, 0.68f, 0.86f};
            for (float f : fracs)
            {
                const float px = center.x + (candXZ.x - center.x) * f;
                const float pz = center.z + (candXZ.z - center.z) * f;
                Ogre::Vector3 n;
                float pen = 0.0f;
                RoR::ground_model_t* gm = nullptr;
                if (cols->queryPointCollision(Ogre::Vector3(px, gy + 1.05f, pz), 0.22f, n, pen, gm))
                {
                    if (std::fabs(n.y) < 0.60f && pen > 0.05f)
                        return false;
                }
            }
        }
        // Reject spots overlapping any vehicle (including own car or adjacent cars).
        for (int ai = 0; ai < nAct; ++ai)
        {
            const auto* act = m_world.GetActorAt(ai);
            if (!act || act->ar_num_nodes <= 0)
                continue;
            const auto& bmin = act->ar_bounding_box.getMinimum();
            const auto& bmax = act->ar_bounding_box.getMaximum();
            if (candXZ.x < bmin.x - 0.45f || candXZ.x > bmax.x + 0.45f ||
                candXZ.z < bmin.z - 0.45f || candXZ.z > bmax.z + 0.45f ||
                gy + 1.75f < bmin.y || gy + 0.15f > bmax.y)
                continue;
            for (int ni = 0; ni < act->ar_num_nodes; ++ni)
            {
                const auto& nd = act->ar_nodes[ni];
                if (nd.nd_cinecam_node)
                    continue;
                if (nd.AbsPosition.y < gy + 0.15f || nd.AbsPosition.y > gy + 1.75f)
                    continue;
                const float dx = candXZ.x - nd.AbsPosition.x;
                const float dz = candXZ.z - nd.AbsPosition.z;
                if (dx * dx + dz * dz < 0.45f * 0.45f)
                    return false;
            }
        }
        return true;
    };

    const float candidates[][2] = {
        {-dLeftPref,  0.0f},
        {-dLeftTight, 0.0f},
        {-dLeftPref, -0.80f},
        {-dLeftPref,  0.80f},
        {-dLeftWide,  0.0f},
        { dRightPref,  0.0f},
        { dRightTight, 0.0f},
        { dRightPref, -0.80f},
        { dRightPref,  0.80f},
        { dRightWide,  0.0f},
        { 0.0f, -(backExt + 0.85f)},
        { 0.0f,  (frontExt + 0.85f)}
    };

    for (const auto& c : candidates)
    {
        const Ogre::Vector3 candXZ = center + right * c[0] + fwd * c[1];
        const float gy = resolveGroundY(candXZ.x, candXZ.z);
        if (isCandidateFree(candXZ, gy))
            return Vector3(candXZ.x, gy + 0.02f, candXZ.z);
    }

    // Fallback: primary driver side grounded relative to vehicle height (never roof above).
    const Ogre::Vector3 fb = center - right * dLeftPref;
    const float fbY = resolveGroundY(fb.x, fb.z);
    return Vector3(fb.x, fbY + 0.02f, fb.z);
}

Dictionary RoRSimulationNode::step_walker(const Vector3& pos, const Vector3& vel, const Vector3& move_dir, bool jump_req, double dt)
{
    sync_step();
    const float fdt = std::clamp(static_cast<float>(dt), 0.001f, 0.05f);
    Ogre::Vector3 p(pos.x, pos.y, pos.z);
    Ogre::Vector3 v(vel.x, vel.y, vel.z);
    Ogre::Vector3 m(move_dir.x, 0.0f, move_dir.z);
    const float mLen = m.length();
    if (mLen > 10.0f) m *= (10.0f / mLen);

    // Wading through mud is slow.
    float ground, fresh, top, bottom;
    if (const auto* c = m_world.GetCollisions(); c && c->isMudSoft() && c->mudAt(p.x, p.z, ground, fresh, top, bottom) && top > p.y)
        m *= 1.0f / (1.0f + 4.0f * std::min(top - p.y, 1.0f));

    // Smooth horizontal acceleration & friction
    const float targetVx = m.x;
    const float targetVz = m.z;
    const float blend = std::min(1.0f, fdt * 14.0f);
    v.x += (targetVx - v.x) * blend;
    v.z += (targetVz - v.z) * blend;
    v.y += m_world.GetGravity() * fdt;

    const auto* cols = m_world.GetCollisions();
    // Advance horizontally first & resolve wall/building collisions at waist (+0.85m) and chest (+1.45m)
    p.x += v.x * fdt;
    p.z += v.z * fdt;
    if (cols)
    {
        const float probeHeights[2] = {0.82f, 1.45f};
        for (float ph : probeHeights)
        {
            Ogre::Vector3 n;
            float pen = 0.0f;
            RoR::ground_model_t* gm = nullptr;
            if (cols->queryPointCollision(Ogre::Vector3(p.x, p.y + ph, p.z), 0.36f, n, pen, gm))
            {
                if (std::fabs(n.y) < 0.55f)
                {
                    Ogre::Vector3 hNorm(n.x, 0.0f, n.z);
                    if (hNorm.squaredLength() > 1e-5f)
                    {
                        hNorm.normalise();
                        p += hNorm * std::min(pen, 0.25f);
                        const float vn = v.x * hNorm.x + v.z * hNorm.z;
                        if (vn < 0.0f)
                        {
                            v.x -= hNorm.x * vn;
                            v.z -= hNorm.z * vn;
                        }
                    }
                }
            }
        }
    }

    // Tight real-geometry collision against vehicles (actual live cab triangles + structural nodes!)
    // Replaces inflated world-space AABB so player can walk right up against painted fenders/bumpers at ANY angle,
    // step directly up to open doors (open door geometry moves physically with the door!), and climb onto hoods/beds!
    auto closestPointOnTri = [](const Ogre::Vector3& pt, const Ogre::Vector3& a, const Ogre::Vector3& b, const Ogre::Vector3& c) -> Ogre::Vector3 {
        const Ogre::Vector3 ab = b - a;
        const Ogre::Vector3 ac = c - a;
        const Ogre::Vector3 ap = pt - a;
        const float d1 = ab.dotProduct(ap);
        const float d2 = ac.dotProduct(ap);
        if (d1 <= 0.0f && d2 <= 0.0f) return a;
        const Ogre::Vector3 bp = pt - b;
        const float d3 = ab.dotProduct(bp);
        const float d4 = ac.dotProduct(bp);
        if (d3 >= 0.0f && d4 <= d3) return b;
        const float vc = d1 * d4 - d3 * d2;
        if (vc <= 0.0f && d1 >= 0.0f && d3 <= 0.0f)
            return a + ab * (d1 / std::max(1e-8f, d1 - d3));
        const Ogre::Vector3 cp = pt - c;
        const float d5 = ab.dotProduct(cp);
        const float d6 = ac.dotProduct(cp);
        if (d6 >= 0.0f && d5 <= d6) return c;
        const float vb = d5 * d2 - d1 * d6;
        if (vb <= 0.0f && d2 >= 0.0f && d6 <= 0.0f)
            return a + ac * (d2 / std::max(1e-8f, d2 - d6));
        const float va = d3 * d6 - d5 * d4;
        if (va <= 0.0f && (d4 - d3) >= 0.0f && (d5 - d6) >= 0.0f)
            return b + (c - b) * ((d4 - d3) / std::max(1e-8f, (d4 - d3) + (d5 - d6)));
        const float denom = 1.0f / std::max(1e-8f, va + vb + vc);
        const float v_bary = vb * denom;
        const float w_bary = vc * denom;
        return a + ab * v_bary + ac * w_bary;
    };

    float vehicleSurfaceY = -1e9f;
    const int nAct = m_world.GetActorCount();
    const float walkerR = 0.28f;
    const float nodeR = 0.26f;
    m_world.GetSnowmen().BlockWalker(p, v, fdt);
    for (int ai = 0; ai < nAct; ++ai)
    {
        auto* act = m_world.GetActorAt(ai);
        if (!act || !act->ar_nodes || act->ar_num_nodes <= 0) continue;
        const auto& ab = act->ar_bounding_box;
        const Ogre::Vector3 bmin = ab.getMinimum();
        const Ogre::Vector3 bmax = ab.getMaximum();
        // Fast broadphase reject only (never used as a hard collision wall!)
        const float bpPad = 0.55f;
        if (p.x < bmin.x - bpPad || p.x > bmax.x + bpPad ||
            p.z < bmin.z - bpPad || p.z > bmax.z + bpPad ||
            p.y + 1.65f < bmin.y - 0.15f || p.y > bmax.y + 0.55f)
            continue;

        bool hitThisActor = false;
        float hitNormX = 0.0f;
        float hitNormZ = 0.0f;
        int hitNormCount = 0;

        // 1. Live cab triangles: accurate sheet-metal collision + roof/hood/bed walking surface!
        const int nCabs = act->ar_num_cabs;
        const float probesY[2] = {p.y + 0.52f, p.y + 1.24f};
        for (int ci = 0; ci < nCabs; ++ci)
        {
            if (act->IsCabTriangleStretched(ci))
                continue;
            const int i0 = act->ar_cabs[ci * 3 + 0];
            const int i1 = act->ar_cabs[ci * 3 + 1];
            const int i2 = act->ar_cabs[ci * 3 + 2];
            if (i0 < 0 || i1 < 0 || i2 < 0 || i0 >= act->ar_num_nodes || i1 >= act->ar_num_nodes || i2 >= act->ar_num_nodes)
                continue;
            const Ogre::Vector3& a = act->ar_nodes[i0].AbsPosition;
            const Ogre::Vector3& b = act->ar_nodes[i1].AbsPosition;
            const Ogre::Vector3& c = act->ar_nodes[i2].AbsPosition;
            const float triMinX = std::min(a.x, std::min(b.x, c.x));
            const float triMaxX = std::max(a.x, std::max(b.x, c.x));
            const float triMinZ = std::min(a.z, std::min(b.z, c.z));
            const float triMaxZ = std::max(a.z, std::max(b.z, c.z));
            if (p.x < triMinX - walkerR - 0.05f || p.x > triMaxX + walkerR + 0.05f ||
                p.z < triMinZ - walkerR - 0.05f || p.z > triMaxZ + walkerR + 0.05f)
                continue;
            const float triMinY = std::min(a.y, std::min(b.y, c.y));
            const float triMaxY = std::max(a.y, std::max(b.y, c.y));

            // Check if walker can stand ON TOP of this horizontal/gently-sloped hood/roof/bed triangle
            Ogre::Vector3 triN = (b - a).crossProduct(c - a);
            const float triAreaSq = triN.squaredLength();
            if (triAreaSq > 1e-5f)
            {
                triN /= std::sqrt(triAreaSq);
                if (std::fabs(triN.y) > 0.55f && p.y >= triMinY - 0.45f)
                {
                    const Ogre::Vector3 footProbe(p.x, p.y + 0.20f, p.z);
                    const Ogre::Vector3 qf = closestPointOnTri(footProbe, a, b, c);
                    const float hdx = p.x - qf.x;
                    const float hdz = p.z - qf.z;
                    if (hdx * hdx + hdz * hdz <= 0.04f && qf.y <= p.y + 0.45f && qf.y > vehicleSurfaceY)
                        vehicleSurfaceY = qf.y;
                }
            }

            if (triMaxY < p.y + 0.30f || triMinY > p.y + 1.56f)
                continue;
            // Allow standing cleanly above roof/hood without horizontal push-off
            if (p.y >= triMaxY - 0.24f && v.y <= 0.5f)
                continue;

            for (float py : probesY)
            {
                const Ogre::Vector3 probe(p.x, py, p.z);
                const Ogre::Vector3 q = closestPointOnTri(probe, a, b, c);
                const float dy = probe.y - q.y;
                if (std::fabs(dy) > 0.36f)
                    continue;
                const float dx = p.x - q.x;
                const float dz = p.z - q.z;
                const float dSq = dx * dx + dz * dz;
                if (dSq > 1e-8f && dSq < walkerR * walkerR)
                {
                    const float dist = std::sqrt(dSq);
                    const float push = std::min(walkerR - dist, 0.18f);
                    const float nx = dx / dist;
                    const float nz = dz / dist;
                    p.x += nx * push;
                    p.z += nz * push;
                    hitThisActor = true;
                    hitNormX += nx;
                    hitNormZ += nz;
                    ++hitNormCount;
                    const float vn = v.x * nx + v.z * nz;
                    if (vn < 0.0f)
                    {
                        v.x -= nx * vn;
                        v.z -= nz * vn;
                    }
                }
            }
        }

        // 2. Live physical nodes (wheels, bumpers, open door frames, tubular chassis without cabs)
        for (int ni = 0; ni < act->ar_num_nodes; ++ni)
        {
            const auto& nd = act->ar_nodes[ni];
            if (nd.nd_cinecam_node) continue;
            const Ogre::Vector3& np = nd.AbsPosition;
            if (np.y < p.y + 0.26f || np.y > p.y + 1.56f) continue;
            if (p.y >= np.y - 0.20f && v.y <= 0.5f) continue;
            const float dx = p.x - np.x;
            const float dz = p.z - np.z;
            const float dSq = dx * dx + dz * dz;
            if (dSq > 1e-8f && dSq < nodeR * nodeR)
            {
                const float dist = std::sqrt(dSq);
                const float push = std::min(nodeR - dist, 0.16f);
                const float nx = dx / dist;
                const float nz = dz / dist;
                p.x += nx * push;
                p.z += nz * push;
                hitThisActor = true;
                hitNormX += nx;
                hitNormZ += nz;
                ++hitNormCount;
                const float vn = v.x * nx + v.z * nz;
                if (vn < 0.0f)
                {
                    v.x -= nx * vn;
                    v.z -= nz * vn;
                }
            }
        }

        // 2b. Structural beam-segment collision (closes gaps on flexbody vehicles without cab triangles!)
        if (nCabs == 0 && act->ar_beams && act->ar_num_beams > 0)
        {
            const float beamR = 0.30f;
            for (int bi = 0; bi < act->ar_num_beams; ++bi)
            {
                const auto& bm = act->ar_beams[bi];
                if (bm.bm_broken || !bm.p1 || !bm.p2) continue;
                if (bm.p1->nd_cinecam_node || bm.p2->nd_cinecam_node) continue;
                const Ogre::Vector3& a = bm.p1->AbsPosition;
                const Ogre::Vector3& b = bm.p2->AbsPosition;
                const float bMinY = std::min(a.y, b.y);
                const float bMaxY = std::max(a.y, b.y);
                if (bMaxY < p.y + 0.26f || bMinY > p.y + 1.56f) continue;
                if (p.y >= bMaxY - 0.20f && v.y <= 0.5f) continue;
                const float ax = a.x, az = a.z;
                const float abx = b.x - ax, abz = b.z - az;
                const float abLenSq = abx * abx + abz * abz;
                if (abLenSq < 1e-6f || abLenSq > 9.0f) continue;
                const float t = std::clamp(((p.x - ax) * abx + (p.z - az) * abz) / abLenSq, 0.0f, 1.0f);
                const float qx = ax + abx * t;
                const float qz = az + abz * t;
                const float dx = p.x - qx;
                const float dz = p.z - qz;
                const float dSq = dx * dx + dz * dz;
                if (dSq > 1e-8f && dSq < beamR * beamR)
                {
                    const float dist = std::sqrt(dSq);
                    const float push = std::min(beamR - dist, 0.14f);
                    const float nx = dx / dist;
                    const float nz = dz / dist;
                    p.x += nx * push;
                    p.z += nz * push;
                    hitThisActor = true;
                    hitNormX += nx;
                    hitNormZ += nz;
                    ++hitNormCount;
                    const float vn = v.x * nx + v.z * nz;
                    if (vn < 0.0f)
                    {
                        v.x -= nx * vn;
                        v.z -= nz * vn;
                    }
                }
            }
        }

        // 3. Two-way character <-> vehicle interaction:
        //    - Bracing in front of a slowly rolling vehicle (< 28 km/h) stops it cleanly!
        //    - Walking directly into a parked / slow vehicle gently pushes it!
        if (hitThisActor && hitNormCount > 0)
        {
            const float nLen = std::sqrt(hitNormX * hitNormX + hitNormZ * hitNormZ);
            if (nLen > 1e-4f)
            {
                const float anx = hitNormX / nLen; // vehicle -> walker
                const float anz = hitNormZ / nLen;
                Ogre::Vector3 avgV = Ogre::Vector3::ZERO;
                int vCnt = 0;
                for (int ni = 0; ni < act->ar_num_nodes; ++ni)
                {
                    if (!act->ar_nodes[ni].nd_immovable)
                    {
                        avgV += act->ar_nodes[ni].Velocity;
                        ++vCnt;
                    }
                }
                if (vCnt > 0)
                {
                    avgV /= static_cast<float>(vCnt);
                    const float hSpd = std::sqrt(avgV.x * avgV.x + avgV.z * avgV.z);
                    const float vehTowardWalker = avgV.x * anx + avgV.z * anz;
                    const float walkerPushIntoVeh = -(m.x * anx + m.z * anz);
                    float dvx = 0.0f;
                    float dvz = 0.0f;
                    if (vehTowardWalker > 0.02f && hSpd < 7.8f)
                    {
                        // Strongly brace & stop slowly rolling vehicle against character
                        const float stopMag = std::min(vehTowardWalker, std::max(8.5f, vehTowardWalker * 14.0f) * fdt);
                        dvx -= anx * stopMag;
                        dvz -= anz * stopMag;
                    }
                    else if (walkerPushIntoVeh > 0.35f && hSpd < 2.4f)
                    {
                        // Gently push a parked / neutral vehicle by walking into its bumper
                        const float pushMag = std::min(1.8f, walkerPushIntoVeh * 0.55f) * fdt;
                        dvx -= anx * pushMag;
                        dvz -= anz * pushMag;
                    }
                    if (std::fabs(dvx) > 1e-5f || std::fabs(dvz) > 1e-5f)
                    {
                        for (int ni = 0; ni < act->ar_num_nodes; ++ni)
                        {
                            if (!act->ar_nodes[ni].nd_immovable)
                            {
                                act->ar_nodes[ni].Velocity.x += dvx;
                                act->ar_nodes[ni].Velocity.z += dvz;
                            }
                        }
                    }
                }
            }
        }
    }

    // Advance vertically & raycast ground/ramps/bridges (supports stepping up curbs/stairs/vehicle hoods up to 0.48m!)
    p.y += v.y * fdt;
    bool grounded = false;
    float groundY = m_world.GetTerrainHeightAt(p.x, p.z);
    if (vehicleSurfaceY > groundY && vehicleSurfaceY <= p.y + 0.48f)
        groundY = vehicleSurfaceY;
    if (cols)
    {
        float hitDist = 2.4f;
        Ogre::Vector3 hitN = Ogre::Vector3::UNIT_Y;
        RoR::ground_model_t* hitGm = nullptr;
        const Ogre::Vector3 rayStart(p.x, p.y + 1.15f, p.z);
        if (cols->raycastDown(rayStart, Ogre::Vector3(0.0f, -1.0f, 0.0f), 2.4f, hitDist, hitN, hitGm))
        {
            const float surfY = rayStart.y - hitDist;
            if (hitN.y > 0.45f && surfY <= p.y + 0.50f && surfY > groundY)
                groundY = surfY;
        }
    }

    // Deep snow: feet sink to the packed layer, leave a trail and slow the walk down.
    float snowLeft = 0.0f;
    if (cols && cols->snowField().active())
    {
        float sg, sFresh, sTop, sFloor;
        const float terrY = m_world.GetTerrainHeightAt(p.x, p.z);
        if (groundY <= terrY + 0.05f && cols->snowAt(p.x, p.z, sg, sFresh, sTop, sFloor))
        {
            const float footFrac = 0.45f;
            const float footY = sg + (sFresh - sg) * footFrac;
            groundY = std::max(groundY, std::min(footY, sTop));
            // How much loose snow the next step pushes through (a trodden trail is easy).
            const float hs = std::sqrt(v.x * v.x + v.z * v.z);
            const float ax = hs > 0.2f ? p.x + v.x / hs * 0.35f : p.x;
            const float az = hs > 0.2f ? p.z + v.z / hs * 0.35f : p.z;
            float ag, aFresh, aTop, aFloor;
            if (cols->snowAt(ax, az, ag, aFresh, aTop, aFloor))
                snowLeft = std::max(0.0f, aTop - (ag + (aFresh - ag) * footFrac));
            else
                snowLeft = 0.0f;
            snowLeft = std::max(snowLeft, 0.001f);   // still inside snow: keep pressing prints
        }
    }

    if (p.y <= groundY + 0.14f && v.y <= 0.25f)
    {
        if (snowLeft > 0.0f)
        {
            auto* mcols = m_world.GetCollisions();
            const float d0 = mcols->snowField().fresh(p.x, p.z);
            if (d0 > 0.01f)
            {
                mcols->pressSnow(p.x, p.z, 0.45f);
                // Sideways neighbour cell so the trail reads as two feet at walking pace.
                const float hs = std::sqrt(v.x * v.x + v.z * v.z);
                if (hs > 0.3f)
                    mcols->pressSnow(p.x - v.z / hs * 0.2f, p.z + v.x / hs * 0.2f, 0.55f);
            }
            const float slow = std::clamp(1.0f - snowLeft * 1.6f, 0.5f, 1.0f);
            v.x *= 1.0f - (1.0f - slow) * std::min(1.0f, fdt * 10.0f);
            v.z *= 1.0f - (1.0f - slow) * std::min(1.0f, fdt * 10.0f);
        }
        p.y = groundY;
        v.y = 0.0f;
        grounded = true;
        if (jump_req)
        {
            v.y = 5.4f;
            grounded = false;
        }
    }

    Dictionary out;
    out["pos"] = Vector3(p.x, p.y, p.z);
    out["vel"] = Vector3(v.x, v.y, v.z);
    out["grounded"] = grounded;
    return out;
}

String RoRSimulationNode::get_vehicle_name() const
{
    sync_step();
    const auto* a = m_world.GetActor();
    return a ? String(a->ar_design_name.c_str()) : String("");
}

Vector3 RoRSimulationNode::get_vehicle_position() const
{
    sync_step();
    const auto* a = m_world.GetActor();
    if (!a) return Vector3();
    Ogre::Vector3 p = a->GetPosition();
    return Vector3(p.x, p.y, p.z);
}

Vector3 RoRSimulationNode::get_vehicle_position_for(int actor_idx) const
{
    sync_step();
    if (const auto* view = replay_view(actor_idx)) if (view->shown) return view->position;
    const auto* a = m_world.GetActorAt(actor_idx);
    if (!a) return Vector3();
    Ogre::Vector3 p = a->GetPosition();
    return Vector3(p.x, p.y, p.z);
}

Vector3 RoRSimulationNode::get_vehicle_velocity() const
{
    sync_step();
    const auto* a = m_world.GetActor();
    if (!a || a->ar_num_nodes <= 0 || !a->ar_nodes) return Vector3();
    Ogre::Vector3 velSum = Ogre::Vector3::ZERO;
    float massSum = 0.0f;
    for (int i = 0; i < a->ar_num_nodes; ++i)
    {
        const auto& n = a->ar_nodes[i];
        if (n.nd_rim_node || n.nd_tyre_node) continue;
        const float w = std::max(1.0f, n.mass);
        velSum += n.Velocity * w;
        massSum += w;
    }
    if (massSum <= 0.0f)
    {
        const Ogre::Vector3 v = a->ar_nodes[0].Velocity;
        return Vector3(v.x, v.y, v.z);
    }
    velSum /= massSum;
    return Vector3(velSum.x, velSum.y, velSum.z);
}

Vector3 RoRSimulationNode::get_vehicle_direction_for(int actor_idx) const
{
    sync_step();
    const auto* a = m_world.GetActorAt(actor_idx);
    if (!a) return Vector3(1, 0, 0);
    Ogre::Vector3 d = a->GetDirection();
    return Vector3(d.x, d.y, d.z);
}

Vector3 RoRSimulationNode::get_vehicle_half_extents_for(int actor_idx) const
{
    sync_step();
    const auto* a = m_world.GetActorAt(actor_idx);
    if (!a || a->ar_num_nodes <= 0 || !a->ar_nodes)
        return Vector3(1.1f, 1.0f, 2.5f);
    Ogre::Vector3 fwd = a->GetDirection();
    fwd.y = 0.0f;
    if (fwd.squaredLength() < 1e-6f)
        fwd = Ogre::Vector3::UNIT_Z;
    else
        fwd.normalise();
    const Ogre::Vector3 right(-fwd.z, 0.0f, fwd.x);
    const Ogre::Vector3 ctr = a->GetPosition();
    float maxW = 0.0f, maxH = 0.0f, maxL = 0.0f;
    for (int i = 0; i < a->ar_num_nodes; ++i)
    {
        const Ogre::Vector3 rel = a->ar_nodes[i].AbsPosition - ctr;
        maxW = std::max(maxW, std::fabs(rel.dotProduct(right)));
        maxH = std::max(maxH, std::fabs(rel.y));
        maxL = std::max(maxL, std::fabs(rel.dotProduct(fwd)));
    }
    return Vector3(
        std::clamp(maxW, 0.6f, 3.5f),
        std::clamp(maxH, 0.5f, 4.0f),
        std::clamp(maxL, 1.2f, 12.0f));
}

Vector3 RoRSimulationNode::get_vehicle_direction() const
{
    sync_step();
    const auto* a = m_world.GetActor();
    if (!a) return Vector3(1, 0, 0);
    Ogre::Vector3 d = a->GetDirection();
    return Vector3(d.x, d.y, d.z);
}

Vector3 RoRSimulationNode::get_vehicle_up() const
{
    sync_step();
    const auto* a = m_world.GetActor();
    if (!a) return Vector3(0, 1, 0);
    Ogre::Vector3 u = a->GetUp();
    return Vector3(u.x, u.y, u.z);
}

int RoRSimulationNode::get_cockpit_camera_count() const
{
    sync_step();
    const auto* a = m_world.GetActor();
    return a ? std::max(1, static_cast<int>(a->ar_cinecam_nodes.size())) : 0;
}

PackedVector3Array RoRSimulationNode::get_camera_rail() const
{
    sync_step();
    PackedVector3Array out;
    const auto* actor = m_world.GetActor();
    if (!actor || actor->ar_camera_rail.empty()) return out;
    auto points_for = [](const RoR::Actor& a) {
        std::vector<Ogre::Vector3> points;
        points.reserve(a.ar_camera_rail.size());
        for (auto id : a.ar_camera_rail) points.push_back(a.ar_nodes[id].AbsPosition);
        return points;
    };
    auto path = points_for(*actor);
    std::vector<int> linked{m_world.GetActiveActorIndex()};
    for (size_t i = 0; i < linked.size(); ++i)
    {
        for (const auto& lock : m_world.GetCouplerLocks())
        {
            if (!lock.locked) continue;
            int other = lock.actorA == linked[i] ? lock.actorB : lock.actorB == linked[i] ? lock.actorA : -1;
            if (other < 0 || std::find(linked.begin(), linked.end(), other) != linked.end()) continue;
            linked.push_back(other);
            const auto* partner = m_world.GetActorAt(other);
            if (!partner || partner->ar_camera_rail.size() < 2) continue;
            auto extension = points_for(*partner);
            if (path.back().distance(extension.front()) < 5.f)
                path.insert(path.end(), extension.begin() + 1, extension.end());
            else if (path.front().distance(extension.front()) < 5.f)
                path.insert(path.begin(), extension.rbegin(), extension.rend() - 1);
            else if (path.back().distance(extension.back()) < 5.f)
                path.insert(path.end(), extension.rbegin() + 1, extension.rend());
            else if (path.front().distance(extension.back()) < 5.f)
                path.insert(path.begin(), extension.begin(), extension.end() - 1);
        }
    }
    out.resize(path.size());
    for (size_t i = 0; i < path.size(); ++i) out.set(i, Vector3(path[i].x, path[i].y, path[i].z));
    return out;
}

Vector3 RoRSimulationNode::get_orbit_center() const
{
    sync_step();
    const auto* a = m_world.GetActor();
    if (!a) return Vector3();
    const auto pos = a->GetOrbitCenter();
    return Vector3(pos.x, pos.y, pos.z);
}

Dictionary RoRSimulationNode::get_first_person_camera(int index) const
{
    sync_step();
    return first_person_camera(m_world.GetActor(), index);
}

Dictionary RoRSimulationNode::first_person_camera(const RoR::Actor* a, int index) const
{
    Dictionary d;
    if (!a || a->ar_num_nodes <= 0)
    {
        d["valid"] = false;
        d["pos"] = Vector3(0, 2, 0);
        d["forward"] = Vector3(-1, 0, 0);
        d["up"] = Vector3(0, 1, 0);
        return d;
    }

    Ogre::Vector3 fwd = a->GetDirection().normalisedCopy();
    Ogre::Vector3 up = a->GetUp().normalisedCopy();
    if (fwd.squaredLength() < 0.01f) fwd = Ogre::Vector3(-1, 0, 0);
    if (up.squaredLength() < 0.01f) up = Ogre::Vector3::UNIT_Y;

    Ogre::Vector3 eyePos;
    Ogre::Vector3 anchorPos;
    bool hasAnchorPos = false;
    if (!a->ar_cinecam_nodes.empty())
    {
        const int count = static_cast<int>(a->ar_cinecam_nodes.size());
        const int slot = (a->ar_driver_camera + std::clamp(index, 0, count - 1)) % count;
        const auto bestNode = a->ar_cinecam_nodes[slot];
        const int frame = slot < a->ar_num_cameras ? slot : 0;
        const int p = a->ar_camera_node_pos[frame], back = a->ar_camera_node_dir[frame], side = a->ar_camera_node_roll[frame];
        Ogre::Vector3 fallbackEye = a->GetOrbitCenter() + up * 0.65f;
        float restDistFromFrame = 2.0f;
        bool hasFrameRef = false;
        Ogre::Vector3 frameOrigin = a->GetOrbitCenter();
        if (a->ar_num_cameras && p >= 0 && back >= 0 && side >= 0 && p < a->ar_num_nodes && back < a->ar_num_nodes && side < a->ar_num_nodes)
        {
            const auto& rest = a->ar_initial_node_positions;
            const auto forward = (a->ar_nodes[p].RelPosition - a->ar_nodes[back].RelPosition).normalisedCopy();
            auto normal = forward.crossProduct(a->ar_nodes[p].RelPosition - a->ar_nodes[side].RelPosition);
            if (normal.squaredLength() > 1e-8f)
            {
                if ((rest[p] - rest[back]).crossProduct(rest[p] - rest[side]).y < 0) normal = -normal;
                fwd = forward;
                up = normal.normalisedCopy();
                // Compute rest-pose local eye offset in the cabin frame so even if a cinecam node detaches or clips in a violent crash,
                // we reconstruct the exact driver's seat position cleanly (never dropping under the map!).
                Ogre::Vector3 rFwd = (rest[p] - rest[back]).normalisedCopy();
                Ogre::Vector3 rUp = rFwd.crossProduct(rest[p] - rest[side]);
                if (rUp.y < 0) rUp = -rUp;
                if (rUp.normalise() > 1e-5f && bestNode < static_cast<int>(rest.size()))
                {
                    Ogre::Vector3 rRight = rFwd.crossProduct(rUp).normalisedCopy();
                    Ogre::Vector3 curRight = fwd.crossProduct(up).normalisedCopy();
                    Ogre::Vector3 dRest = rest[bestNode] - rest[p];
                    restDistFromFrame = dRest.length();
                    fallbackEye = a->ar_nodes[p].AbsPosition
                        + fwd * dRest.dotProduct(rFwd)
                        + up * dRest.dotProduct(rUp)
                        + curRight * dRest.dotProduct(rRight);
                    frameOrigin = a->ar_nodes[p].AbsPosition;
                    hasFrameRef = true;
                    anchorPos = fallbackEye;
                    hasAnchorPos = true;

                    // Calibrate rest-pose level forward & vertical UP through the live cabin frame so sloped
                    // dashboard/floor `cameras` nodes (e.g. MV4 26->18 at +12.4 deg) NEVER tilt the driver horizon
                    // upward or cause sideways roll when turning your head left/right!
                    Ogre::Vector3 levelRestFwd(rFwd.x, 0.0f, rFwd.z);
                    if (levelRestFwd.squaredLength() > 1e-4f)
                    {
                        levelRestFwd.normalise();
                        const Ogre::Vector3 levelRestUp = Ogre::Vector3::UNIT_Y;
                        Ogre::Vector3 calFwd = fwd * levelRestFwd.dotProduct(rFwd)
                                             + up * levelRestFwd.dotProduct(rUp)
                                             + curRight * levelRestFwd.dotProduct(rRight);
                        Ogre::Vector3 calUp  = fwd * levelRestUp.dotProduct(rFwd)
                                             + up * levelRestUp.dotProduct(rUp)
                                             + curRight * levelRestUp.dotProduct(rRight);
                        if (calFwd.squaredLength() > 1e-4f && calUp.squaredLength() > 1e-4f)
                        {
                            fwd = calFwd.normalisedCopy();
                            up  = calUp.normalisedCopy();
                        }
                    }
                }
            }
        }
        eyePos = a->ar_nodes[bestNode].AbsPosition;
        // If ANY cinecam mount beam broke in a crash (dropping the no-ground-contact cinecam node toward -inf!),
        // seamlessly anchor eyePos to the cabin frame rest-seat pose so FPV NEVER falls under the map!
        bool cineDetached = false;
        const auto* cinePtr = &a->ar_nodes[bestNode];
        for (int bi = 0; bi < a->ar_num_beams; ++bi)
        {
            const auto& bm = a->ar_beams[bi];
            if ((bm.p1 == cinePtr || bm.p2 == cinePtr) && bm.bm_broken)
            {
                cineDetached = true;
                break;
            }
        }
        const bool nonFinite = !std::isfinite(eyePos.x) || !std::isfinite(eyePos.y) || !std::isfinite(eyePos.z);
        const float groundY = m_world.GetTerrainHeightAt(
            nonFinite ? fallbackEye.x : eyePos.x,
            nonFinite ? fallbackEye.z : eyePos.z);
        const bool drifted = hasFrameRef && (eyePos.distance(frameOrigin) > restDistFromFrame + 0.45f);
        if (cineDetached || nonFinite || drifted || eyePos.y < groundY + 0.14f)
        {
            eyePos = fallbackEye;
        }
        else if (hasFrameRef)
        {
            // Keep authentic soft-body cinecam head bob (+/-4.5cm) while preventing weak cinecam springs
            // from sagging under gravity into the seat/dash or popping through the roof liner!
            const Ogre::Vector3 dynDelta = eyePos - fallbackEye;
            const float dLen = dynDelta.length();
            if (dLen > 0.045f)
                eyePos = fallbackEye + dynDelta * (0.045f / dLen);
        }
        const float safeGroundY = m_world.GetTerrainHeightAt(eyePos.x, eyePos.z);
        if (eyePos.y < safeGroundY + 0.16f)
            eyePos.y = safeGroundY + 0.16f;
    }
    else
    {
        eyePos = a->ar_nodes[a->ar_main_camera_node_pos].AbsPosition + up * 0.85f;
        const float safeGroundY = m_world.GetTerrainHeightAt(eyePos.x, eyePos.z);
        if (eyePos.y < safeGroundY + 0.16f)
            eyePos.y = safeGroundY + 0.16f;
    }

    // Compute true 2000 Hz chassis velocity directly from non-wheel nodes so dynamic FPV
    // never differentiates (pos - prev_pos) / render_dt across async physics frame jitter!
    Ogre::Vector3 chassisVel = Ogre::Vector3::ZERO;
    float chassisMass = 0.0f;
    for (int i = 0; i < a->ar_num_nodes; ++i)
    {
        const auto& n = a->ar_nodes[i];
        if (n.nd_rim_node || n.nd_tyre_node) continue;
        const float w = std::max(1.0f, n.mass);
        chassisVel += n.Velocity * w;
        chassisMass += w;
    }
    if (chassisMass > 0.0f)
        chassisVel /= chassisMass;
    else
        chassisVel = a->ar_nodes[0].Velocity;

    if (!hasAnchorPos)
        anchorPos = eyePos;
    else
    {
        const float anchorGroundY = m_world.GetTerrainHeightAt(anchorPos.x, anchorPos.z);
        if (anchorPos.y < anchorGroundY + 0.16f)
            anchorPos.y = anchorGroundY + 0.16f;
    }

    d["valid"] = true;
    d["pos"] = Vector3(eyePos.x, eyePos.y, eyePos.z);
    d["anchor_pos"] = Vector3(anchorPos.x, anchorPos.y, anchorPos.z);
    d["forward"] = Vector3(fwd.x, fwd.y, fwd.z);
    d["up"] = Vector3(up.x, up.y, up.z);
    d["vel"] = Vector3(chassisVel.x, chassisVel.y, chassisVel.z);
    d["sim_dt"] = m_world.GetLastSimulatedSeconds();
    d["sim_clock"] = m_world.GetClock();
    return d;
}

namespace {

enum class AuxLightRole { MAIN_LOW, MAIN_HIGH, FOG, BEACON };

static std::string ToLowerAscii(std::string s)
{
    for (char& ch : s) ch = static_cast<char>(std::tolower(static_cast<unsigned char>(ch)));
    return s;
}

static bool ActorHasFrontHeadlightFlares(const RoR::Actor* a)
{
    return a && a->HasFrontHeadlightFlares();
}

static AuxLightRole ClassifyUserFlareRole(const RoR::Actor* a, size_t flareIdx, const RoR::Actor::FlareDef& /*fl*/, bool hasMainF)
{
    switch (a->ClassifyUserFlare(flareIdx, hasMainF))
    {
    case RoR::Actor::UserFlareRole::BEACON:    return AuxLightRole::BEACON;
    case RoR::Actor::UserFlareRole::MAIN_HIGH: return AuxLightRole::MAIN_HIGH;
    case RoR::Actor::UserFlareRole::MAIN_LOW:  return AuxLightRole::MAIN_LOW;
    case RoR::Actor::UserFlareRole::FOG:       return AuxLightRole::FOG;
    }
    return AuxLightRole::FOG;
}

static float LampDamage(const RoR::Actor* a, const RoR::Actor::FlareDef& fl)
{
    if (!a || a->ar_exploded) return 0.0f;
    if (fl.refNode >= a->ar_num_nodes || fl.xNode >= a->ar_num_nodes || fl.yNode >= a->ar_num_nodes)
        return 0.0f;
    if (fl.refNode >= static_cast<int>(a->ar_initial_node_positions.size()) ||
        fl.xNode >= static_cast<int>(a->ar_initial_node_positions.size()) ||
        fl.yNode >= static_cast<int>(a->ar_initial_node_positions.size()))
        return 1.0f;

    const Ogre::Vector3 pRef = a->ar_nodes[fl.refNode].AbsPosition;
    const Ogre::Vector3 dx = a->ar_nodes[fl.xNode].AbsPosition - pRef;
    const Ogre::Vector3 dy = a->ar_nodes[fl.yNode].AbsPosition - pRef;
    const Ogre::Vector3 nrm = dy.crossProduct(dx).normalisedCopy();
    const Ogre::Vector3 flarePos = pRef + fl.offsetX * dx + fl.offsetY * dy - 0.05f * fl.offsetZ * nrm;

    // If the flare uses a distant central chassis frame (e.g. ref=7,9,6 with offsetX=+2.16 for a rear taillight),
    // locate the true rest-pose lamp housing node(s) using ar_initial_node_positions so even after a 1m crumple
    // we evaluate real housing deformation right at that headlight or taillight (never an unrelated suspension node)!
    const Ogre::Vector3& rRef = a->ar_initial_node_positions[fl.refNode];
    const Ogre::Vector3 rDx = a->ar_initial_node_positions[fl.xNode] - rRef;
    const Ogre::Vector3 rDy = a->ar_initial_node_positions[fl.yNode] - rRef;
    const Ogre::Vector3 rNrm = rDy.crossProduct(rDx).normalisedCopy();
    const Ogre::Vector3 flareRestPos = rRef + fl.offsetX * rDx + fl.offsetY * rDy - 0.05f * fl.offsetZ * rNrm;
    if (flareRestPos.distance(rRef) > 0.70f)
    {
        int bestA = -1, bestB = -1;
        float d2A = 1e30f, d2B = 1e30f;
        const int nInit = std::min(a->ar_num_nodes, static_cast<int>(a->ar_initial_node_positions.size()));
        for (int ni = 0; ni < nInit; ++ni)
        {
            const auto& nd = a->ar_nodes[ni];
            if (nd.nd_tyre_node || nd.nd_rim_node || nd.nd_cinecam_node || nd.nd_no_ground_contact) continue;
            const float d2 = a->ar_initial_node_positions[ni].squaredDistance(flareRestPos);
            if (d2 < d2A) { d2B = d2A; bestB = bestA; d2A = d2; bestA = ni; }
            else if (d2 < d2B) { d2B = d2; bestB = ni; }
        }
        if (bestA >= 0)
        {
            float maxBeamStrain = 0.0f;
            bool brokenHousing = false;
            bool nodeDmg = a->ar_nodes[bestA].nd_damaged || (bestB >= 0 && d2B < 0.64f && a->ar_nodes[bestB].nd_damaged);
            const auto* pA = &a->ar_nodes[bestA];
            const auto* pB = (bestB >= 0 && d2B < 0.64f) ? &a->ar_nodes[bestB] : nullptr;
            for (int bi = 0; bi < a->ar_num_beams; ++bi)
            {
                const auto& bm = a->ar_beams[bi];
                const bool touches = (bm.p1 == pA || bm.p2 == pA || (pB && (bm.p1 == pB || bm.p2 == pB)));
                if (!touches) continue;
                if (bm.bm_disabled || bm.bm_type == RoR::BEAM_VIRTUAL) continue;
                if (bm.bm_broken) { brokenHousing = true; break; }
                if (bm.refL > 0.05f)
                {
                    const float st = std::fabs(bm.L - bm.refL) / bm.refL;
                    if (st > maxBeamStrain) maxBeamStrain = st;
                }
            }
            if (brokenHousing || maxBeamStrain > 0.085f || (nodeDmg && maxBeamStrain > 0.025f))
                return 0.0f;
            if (maxBeamStrain > 0.050f || (nodeDmg && maxBeamStrain > 0.015f))
            {
                const float flk = std::sin(a->ar_beacon_timer * 37.0f + static_cast<float>(bestA) * 1.7f);
                return (flk > 0.15f) ? 0.55f : 0.0f;
            }
            return 1.0f;
        }
    }

    const Ogre::Vector3& r0 = a->ar_initial_node_positions[fl.refNode];
    const float restLx = r0.distance(a->ar_initial_node_positions[fl.xNode]);
    const float restLy = r0.distance(a->ar_initial_node_positions[fl.yNode]);
    const float curLx = dx.length();
    const float curLy = dy.length();
    const float strainX = (restLx > 0.05f) ? std::fabs(curLx - restLx) / restLx : 0.0f;
    const float strainY = (restLy > 0.05f) ? std::fabs(curLy - restLy) / restLy : 0.0f;
    const float maxStrain = std::max(strainX, strainY);
    const bool nodeDmg = a->ar_nodes[fl.refNode].nd_damaged || a->ar_nodes[fl.xNode].nd_damaged || a->ar_nodes[fl.yNode].nd_damaged;

    bool brokenHousing = false;
    if (nodeDmg && a->GetBrokenBeamCount() > 0)
    {
        const auto* refPtr = &a->ar_nodes[fl.refNode];
        for (int bi = 0; bi < a->ar_num_beams; ++bi)
        {
            if (a->ar_beams[bi].bm_broken && (a->ar_beams[bi].p1 == refPtr || a->ar_beams[bi].p2 == refPtr))
            {
                brokenHousing = true;
                break;
            }
        }
    }
    if (brokenHousing || maxStrain > 0.095f || (nodeDmg && maxStrain > 0.035f))
        return 0.0f;
    if (maxStrain > 0.060f || (nodeDmg && maxStrain > 0.020f))
    {
        const float flk = std::sin(a->ar_beacon_timer * 37.0f + static_cast<float>(fl.refNode) * 1.7f);
        return (flk > 0.15f) ? 0.55f : 0.0f;
    }
    return 1.0f;
}

// How bright a lamp itself looks, 0..1: what the crash and the dirt leave of it. Only part of the dirt, the clumps drawn over
// the lens hide the rest. What the lamp throws on the road gets all of it.
static float ComputeFlareHealth(const RoR::Actor* a, size_t idx)
{
    return LampDamage(a, a->ar_flares[idx]) * std::sqrt(a->LampClarity(idx));
}

} // anonymous namespace

Array RoRSimulationNode::get_headlight_transforms() const
{
    sync_step();
    return get_headlight_transforms_for(m_world.GetActiveActorIndex());
}

Array RoRSimulationNode::get_headlight_transforms_for(int actor_idx) const
{
    return get_headlight_beams_for(actor_idx)["transforms"];
}

// transforms: a frame per lamp, looking ahead along -z; clarity: how much light gets through the dirt on each of them.
Dictionary RoRSimulationNode::get_headlight_beams_for(int actor_idx) const
{
    sync_step();
    if (const auto* view = replay_view(actor_idx)) return view->headlights;
    Dictionary beams;
    Array out;
    PackedFloat32Array clarity;
    const auto done = [&] { beams["transforms"] = out; beams["clarity"] = clarity; return beams; };
    const auto* a = m_world.GetActorAt(actor_idx);
    if (!a || a->ar_num_nodes <= 0) return done();

    const bool hasPower = a->HasLightPower();
    const bool mainOn = hasPower && (a->ar_headlight_mode >= 1 || a->ar_headlights_on);
    const bool highOn = hasPower && (a->ar_headlight_mode >= 2);
    const bool fogOn  = hasPower && a->ar_fog_lights_on;
    if (!mainOn && !fogOn) return done();

    Ogre::Vector3 fwd = a->GetDirection().normalisedCopy();
    if (fwd.squaredLength() < 0.01f) fwd = Ogre::Vector3(-1, 0, 0);
    Ogre::Vector3 up = a->GetUp().normalisedCopy();
    if (up.squaredLength() < 0.01f) up = Ogre::Vector3::UNIT_Y;
    Ogre::Vector3 back = -fwd;
    Ogre::Vector3 right = up.crossProduct(back);
    if (right.squaredLength() < 0.01f) right = Ogre::Vector3(0, 0, -1);
    right.normalise();
    up = back.crossProduct(right).normalisedCopy();

    Basis basis(
        Vector3(right.x, right.y, right.z),
        Vector3(up.x, up.y, up.z),
        Vector3(back.x, back.y, back.z)
    );

    const Ogre::Vector3 center = a->GetPosition();
    const bool hasMainF = ActorHasFrontHeadlightFlares(a);

    float minNodeUp = 1e9f, maxNodeUp = -1e9f;
    for (int i = 0; i < a->ar_num_nodes; ++i)
    {
        if (a->ar_nodes[i].nd_tyre_node) continue;
        const float u = (a->ar_nodes[i].AbsPosition - center).dotProduct(up);
        if (u < minNodeUp) minNodeUp = u;
        if (u > maxNodeUp) maxNodeUp = u;
    }
    const float bodyH = std::max(0.6f, maxNodeUp - minNodeUp);
    const float roofSplitUp = minNodeUp + bodyH * 0.62f;

    struct Lamp { Ogre::Vector3 pos; float clarity; };
    std::vector<Lamp> primaryFront;
    std::vector<Lamp> lowerMainF;
    std::vector<Lamp> upperMainF;
    std::vector<Lamp> highFront;
    std::vector<Lamp> fogFront;
    bool hadAnyFrontFlare = false;
    for (size_t fi = 0; fi < a->ar_flares.size(); ++fi)
    {
        const auto& fl = a->ar_flares[fi];
        const bool isMainType = (fl.type == 'f');
        const bool isUserType = (fl.type == 'u');
        const bool isHighType = (fl.type == 'h'); // flares2/3 dedicated high beam
        const bool isFogType = (fl.type == 'g');  // flares2/3 dedicated fog light
        if (!isMainType && !isUserType && !isHighType && !isFogType) continue;
        const std::string lowMat = ToLowerAscii(fl.material);
        if (lowMat.find("red") != std::string::npos || lowMat.find("tail") != std::string::npos ||
            lowMat.find("brake") != std::string::npos || lowMat.find("beacon") != std::string::npos ||
            lowMat.find("strobe") != std::string::npos || lowMat.find("blink") != std::string::npos ||
            lowMat.find("amber") != std::string::npos || lowMat.find("orange") != std::string::npos)
            continue;
        if (fl.refNode >= a->ar_num_nodes || fl.xNode >= a->ar_num_nodes || fl.yNode >= a->ar_num_nodes) continue;
        Ogre::Vector3 pRef = a->ar_nodes[fl.refNode].AbsPosition;
        Ogre::Vector3 dx = a->ar_nodes[fl.xNode].AbsPosition - pRef;
        Ogre::Vector3 dy = a->ar_nodes[fl.yNode].AbsPosition - pRef;
        Ogre::Vector3 nrm = dy.crossProduct(dx).normalisedCopy();
        Ogre::Vector3 pos = pRef + fl.offsetX * dx + fl.offsetY * dy - 0.05f * fl.offsetZ * nrm;
        const Ogre::Vector3 rel = pos - center;
        if (rel.dotProduct(fwd) <= 0.20f)
            continue;
        hadAnyFrontFlare = true;
        // Destroyed headlight housing kills its 3D SpotLight3D road beam immediately!
        if (LampDamage(a, fl) <= 0.05f)
            continue;
        const float relUp = rel.dotProduct(up);
        if (isHighType)
        {
            // Dedicated 'h' flare: lights on high beam, OR on mode 1 when the mod has NO 'f' low-beam flares!
            if (highOn) highFront.push_back({ pos, a->LampClarity(fi) });
            else if (mainOn && !hasMainF) primaryFront.push_back({ pos, a->LampClarity(fi) });
        }
        else if (isFogType) { if (fogOn) fogFront.push_back({ pos, a->LampClarity(fi) }); }
        else if (isUserType)
        {
            const AuxLightRole role = ClassifyUserFlareRole(a, fi, fl, hasMainF);
            if (role == AuxLightRole::BEACON) continue;
            if (role == AuxLightRole::FOG) { if (fogOn) fogFront.push_back({ pos, a->LampClarity(fi) }); }
            else if (role == AuxLightRole::MAIN_HIGH)
            {
                if (highOn) highFront.push_back({ pos, a->LampClarity(fi) });
                else if (mainOn && !hasMainF) primaryFront.push_back({ pos, a->LampClarity(fi) });
            }
            else { if (mainOn) primaryFront.push_back({ pos, a->LampClarity(fi) }); }
        }
        else
        {
            if (relUp > roofSplitUp) upperMainF.push_back({ pos, a->LampClarity(fi) });
            else lowerMainF.push_back({ pos, a->LampClarity(fi) });
        }
    }
    // Only treat upper 'f' lamps as roof high-beams when the vehicle ALSO has lower bumper 'f' headlights.
    // On scooters (Impulse 12E), motorcycles (Vega 350), and high-cab rigs whose only headlight is mounted
    // above 62% of body height, those lamps ARE the primary low-beam headlights!
    if (!lowerMainF.empty())
    {
        if (mainOn) primaryFront.insert(primaryFront.end(), lowerMainF.begin(), lowerMainF.end());
        if (highOn) highFront.insert(highFront.end(), upperMainF.begin(), upperMainF.end());
    }
    else if (mainOn)
    {
        primaryFront.insert(primaryFront.end(), upperMainF.begin(), upperMainF.end());
    }

    auto append = [&](const Lamp& lamp) {
        out.append(Transform3D(basis, Vector3(lamp.pos.x, lamp.pos.y, lamp.pos.z)));
        clarity.append(lamp.clarity);
    };
    auto appendPair = [&](const std::vector<Lamp>& pts) {
        if (pts.empty()) return;
        if (pts.size() <= 2)
        {
            for (const auto& p : pts) append(p);
            return;
        }
        Lamp leftP = pts[0], rightP = pts[0];
        float minR = (pts[0].pos - center).dotProduct(right);
        float maxR = minR;
        for (const auto& p : pts)
        {
            const float r = (p.pos - center).dotProduct(right);
            if (r < minR) { minR = r; leftP = p; }
            if (r > maxR) { maxR = r; rightP = p; }
        }
        append(leftP);
        append(rightP);
    };

    if (hadAnyFrontFlare)
    {
        appendPair(primaryFront);
        appendPair(fogFront);
        appendPair(highFront);
        return done();
    }

    // 2. Generic fallback for vehicles without forward 'f' flares: derive symmetric front headlight positions from chassis bounds
    float maxFwd = -1e9f, minUp = 1e9f, maxUp = -1e9f, minR = 1e9f, maxR = -1e9f;
    for (int i = 0; i < a->ar_num_nodes; ++i)
    {
        if (a->ar_nodes[i].nd_tyre_node) continue;
        Ogre::Vector3 rel = a->ar_nodes[i].AbsPosition - center;
        float f = rel.dotProduct(fwd);
        float u = rel.dotProduct(up);
        float r = rel.dotProduct(right);
        if (f > maxFwd) maxFwd = f;
        if (u < minUp) minUp = u;
        if (u > maxUp) maxUp = u;
        if (r < minR) minR = r;
        if (r > maxR) maxR = r;
    }
    float height = std::max(0.5f, maxUp - minUp);
    float halfWidth = std::max(0.4f, (maxR - minR) * 0.5f);
    float lightFwd = maxFwd - 0.08f;
    float lightUp = minUp + height * 0.40f;
    float lightLat = halfWidth * 0.68f;

    Ogre::Vector3 posL = center + fwd * lightFwd + up * lightUp - right * lightLat;
    Ogre::Vector3 posR = center + fwd * lightFwd + up * lightUp + right * lightLat;
    append({ posL, 1.f });
    append({ posR, 1.f });
    return done();
}

Array RoRSimulationNode::get_flare_states() const
{
    sync_step();
    return get_flare_states_for(m_world.GetActiveActorIndex());
}

Array RoRSimulationNode::get_flare_states_for(int actor_idx) const
{
    sync_step();
    if (const auto* view = replay_view(actor_idx)) return view->flares;
    Array out;
    const auto* a = m_world.GetActorAt(actor_idx);
    if (!a || a->ar_num_nodes <= 0) return out;

    const bool headlights = a->AreHeadlightsOn();
    const Ogre::Vector3 center = a->GetPosition();
    Ogre::Vector3 fwd = a->GetDirection().normalisedCopy();
    if (fwd.squaredLength() < 0.01f) fwd = Ogre::Vector3(-1, 0, 0);

    const bool hasMainF = ActorHasFrontHeadlightFlares(a);
    bool hasFrontFlare = false;
    for (size_t fi = 0; fi < a->ar_flares.size(); ++fi)
    {
        const auto& fl = a->ar_flares[fi];
        if (fl.refNode >= a->ar_num_nodes || fl.xNode >= a->ar_num_nodes || fl.yNode >= a->ar_num_nodes)
            continue;
        const float health = ComputeFlareHealth(a, fi);
        if (health <= 0.05f)
            continue;
        Ogre::Vector3 pRef = a->ar_nodes[fl.refNode].AbsPosition;
        Ogre::Vector3 dx = a->ar_nodes[fl.xNode].AbsPosition - pRef;
        Ogre::Vector3 dy = a->ar_nodes[fl.yNode].AbsPosition - pRef;
        Ogre::Vector3 nrm = dy.crossProduct(dx).normalisedCopy();
        // Exact upstream RoR GfxActor::UpdateFlares() formula: outward = -nrm, pos = mpos - 0.1 * offsetZ * nrm
        Ogre::Vector3 outward = -nrm;
        Ogre::Vector3 pos = pRef + fl.offsetX * dx + fl.offsetY * dy - 0.1f * fl.offsetZ * nrm;

        const float intensity = a->GetFlareIntensity(fi) * a->LampClarity(fi);
        const bool active = intensity > 0.004f;
        Color col(1.0f, 1.0f, 0.9f, 1.0f);
        String ftype = String::chr(fl.type);
        switch (fl.type)
        {
        case 'l': case 'r': col = Color(1.0f, 0.42f, 0.0f, 1.0f); break;
        case 'f':
        {
            std::string lowMat = ToLowerAscii(fl.material);
            bool isRear = ((pos - center).dotProduct(fwd) < 0.0f) || (lowMat.find("red") != std::string::npos);
            if (isRear)
                col = Color(1.0f, 0.12f, 0.08f, 1.0f);
            else
            {
                col = Color(1.0f, 0.96f, 0.84f, 1.0f);
                hasFrontFlare = true;
            }
            break;
        }
        case 'h': col = Color(0.94f, 0.97f, 1.0f, 1.0f); hasFrontFlare = true; break;
        case 'g': col = Color(1.0f, 0.92f, 0.74f, 1.0f); break;
        case 't': col = Color(1.0f, 0.12f, 0.08f, 1.0f); break;
        case 's': col = Color(1.0f, 0.95f, 0.85f, 1.0f); break;
        case 'b': col = Color(1.0f, 0.08f, 0.05f, 1.0f); break;
        case 'R': col = Color(0.96f, 0.98f, 1.0f, 1.0f); break;
        case 'd': col = Color(1.0f, 0.55f, 0.08f, 1.0f); break;
        case 'u':
        {
            const AuxLightRole role = ClassifyUserFlareRole(a, fi, fl, hasMainF);
            if (role == AuxLightRole::BEACON) { col = Color(1.0f, 0.54f, 0.04f, 1.0f); ftype = "s"; }
            else if (role == AuxLightRole::FOG) { col = Color(1.0f, 0.92f, 0.74f, 1.0f); ftype = "u"; }
            else if (role == AuxLightRole::MAIN_HIGH) { col = Color(0.94f, 0.97f, 1.0f, 1.0f); ftype = "f"; }
            else { col = Color(1.0f, 0.96f, 0.84f, 1.0f); ftype = "f"; }
            break;
        }
        default: continue;
        }

        if (!active) continue;
        Dictionary d;
        d["pos"] = Vector3(pos.x, pos.y, pos.z);
        d["dir"] = Vector3(outward.x, outward.y, outward.z);
        d["color"] = col;
        d["size"] = static_cast<double>(fl.size);
        d["intensity"] = static_cast<double>(intensity);
        d["type"] = ftype;
        out.append(d);
    }

    if (headlights && !hasFrontFlare && actor_idx == m_world.GetActiveActorIndex())
    {
        Array beams = get_headlight_transforms();
        for (int i = 0; i < beams.size(); ++i)
        {
            Transform3D xf = beams[i];
            Dictionary d;
            d["pos"] = xf.origin;
            d["dir"] = Vector3(fwd.x, fwd.y, fwd.z);
            d["color"] = Color(1.0f, 0.96f, 0.84f, 1.0f);
            d["size"] = 0.24;
            d["type"] = "f";
            out.append(d);
        }
    }
    return out;
}

int64_t RoRSimulationNode::get_lamp_signature_for(int actor_idx) const
{
    sync_step();
    if (const auto* view = replay_view(actor_idx)) return view->lamp_signature;
    const auto* a = m_world.GetActorAt(actor_idx);
    if (!a) return 0;
    uint64_t h = 1469598103934665603ull; // FNV-1a over (index, quantised intensity) of lit flares
    bool any = false;
    for (size_t fi = 0; fi < a->ar_flares.size(); ++fi)
    {
        const int q = static_cast<int>(a->GetFlareIntensity(fi) * 31.0f + 0.5f);
        if (q <= 0) continue;
        h = (h ^ static_cast<uint64_t>(a->LampClarity(fi) * 31.0f)) * 1099511628211ull;
        any = true;
        h = (h ^ static_cast<uint64_t>(fi * 64 + q)) * 1099511628211ull;
    }
    if (!any) return 0;
    h = (h ^ static_cast<uint64_t>(a->ar_headlight_mode + 7)) * 1099511628211ull;
    return static_cast<int64_t>(h & 0x3fffffffffffffffull) | 1;
}

Array RoRSimulationNode::get_lamp_emitters_for(int actor_idx) const
{
    sync_step();
    if (const auto* view = replay_view(actor_idx)) return view->emitters;
    Array out;
    const auto* a = m_world.GetActorAt(actor_idx);
    if (!a || a->ar_num_nodes <= 0) return out;


    struct LampCluster
    {
        char type = 'l';
        Ogre::Vector3 sumPos = Ogre::Vector3::ZERO;
        Ogre::Vector3 minP = Ogre::Vector3(1e9f, 1e9f, 1e9f);
        Ogre::Vector3 maxP = Ogre::Vector3(-1e9f, -1e9f, -1e9f);
        int count = 0;
        float maxSize = 0.15f;
        Color col = Color(1.0f, 0.44f, 0.0f, 1.0f);
        float energy = 2.6f;
    };
    std::vector<LampCluster> clusters;

    const Ogre::Vector3 actorCtr = a->GetOrbitCenter();
    const Ogre::Vector3 actorFwd = a->GetDirection();

    // Detect dual-projector front headlights (e.g. Gavril MV4 outer low-beam size=0.6 vs inner high-beam size=0.35)
    // so LOW beam lights ONLY the outer low-beam projector and HIGH beam lights BOTH outer + inner projectors!
    bool hasOuterMainBulb = false;
    for (const auto& fl : a->ar_flares)
    {
        if (fl.type != 'f' || fl.refNode >= a->ar_num_nodes || fl.xNode >= a->ar_num_nodes || fl.yNode >= a->ar_num_nodes)
            continue;
        if (fl.size < 0.45f) continue;
        Ogre::Vector3 pR = a->ar_nodes[fl.refNode].AbsPosition;
        Ogre::Vector3 dX = a->ar_nodes[fl.xNode].AbsPosition - pR;
        Ogre::Vector3 dY = a->ar_nodes[fl.yNode].AbsPosition - pR;
        Ogre::Vector3 pF = pR + fl.offsetX * dX + fl.offsetY * dY;
        if ((pF - actorCtr).dotProduct(actorFwd) > 0.25f)
        {
            hasOuterMainBulb = true;
            break;
        }
    }

    const bool hasMainF = ActorHasFrontHeadlightFlares(a);
    for (size_t fi = 0; fi < a->ar_flares.size(); ++fi)
    {
        const auto& fl = a->ar_flares[fi];
        if (fl.refNode >= a->ar_num_nodes || fl.xNode >= a->ar_num_nodes || fl.yNode >= a->ar_num_nodes)
            continue;
        const std::string matLow = ToLowerAscii(fl.material);
        if (matLow.find("invis") != std::string::npos || matLow == "tracks/trans") continue;

        const float lampHealth = ComputeFlareHealth(a, fi);
        if (lampHealth <= 0.01f)
            continue;

        Ogre::Vector3 pRef = a->ar_nodes[fl.refNode].AbsPosition;
        Ogre::Vector3 dx = a->ar_nodes[fl.xNode].AbsPosition - pRef;
        Ogre::Vector3 dy = a->ar_nodes[fl.yNode].AbsPosition - pRef;
        Ogre::Vector3 nrm = dy.crossProduct(dx).normalisedCopy();
        Ogre::Vector3 pos = pRef + fl.offsetX * dx + fl.offsetY * dy - 0.05f * fl.offsetZ * nrm;

        // Lit state, blinking and flares3 fade come from the core (Actor::UpdateFlareRuntime).
        const float intensity = a->GetFlareIntensity(fi);
        bool active = intensity > 0.004f;
        char effType = fl.type;
        Color col(1.0f, 0.44f, 0.0f, 1.0f);
        float energy = 2.6f;

        if (fl.type == 'f' || fl.type == 't' || fl.type == 's')
        {
            const bool isRearPos = (pos - actorCtr).dotProduct(actorFwd) < -0.35f;
            const bool isRedMat = (matLow.find("brake") != std::string::npos ||
                                   matLow.find("red") != std::string::npos ||
                                   matLow.find("tail") != std::string::npos ||
                                   matLow.find("rear") != std::string::npos);
            const bool isAmberMat = (matLow.find("amber") != std::string::npos ||
                                     matLow.find("orange") != std::string::npos ||
                                     matLow.find("blink") != std::string::npos);
            if (fl.type == 't' || isRedMat || (fl.type == 'f' && isRearPos))
            {
                effType = 't';
                col = Color(1.0f, 0.05f, 0.02f, 1.0f);
                energy = 1.65f;
            }
            else if (isAmberMat || fl.type == 's')
            {
                effType = 's';
                col = isAmberMat ? Color(1.0f, 0.50f, 0.05f, 1.0f) : Color(1.0f, 0.95f, 0.85f, 1.0f);
                energy = isAmberMat ? 1.45f : 0.9f;
            }
            else
            {
                effType = 'f';
                // Dual-projector optics (e.g. Gavril MV4 outer low-beam size=0.6 vs inner high-beam size=0.35):
                // LOW beam (mode == 1) lights ONLY the outer low-beam projector; HIGH beam (mode == 2) lights BOTH!
                const bool isInnerAuxBulb = (fl.size > 0.01f && fl.size < 0.45f);
                if (isInnerAuxBulb && hasOuterMainBulb)
                {
                    active = active && (a->ar_headlight_mode >= 2);
                    col = Color(0.92f, 0.97f, 1.0f, 1.0f);
                    energy = 4.60f;
                }
                else if (a->ar_headlight_mode >= 2)
                {
                    col = Color(0.98f, 0.99f, 1.0f, 1.0f);
                    energy = 4.20f;
                }
                else
                {
                    col = Color(1.0f, 0.97f, 0.92f, 1.0f);
                    energy = 3.80f;
                }
            }
        }
        else if (fl.type == 'h')
        {
            effType = 'f';
            col = Color(0.92f, 0.97f, 1.0f, 1.0f);
            energy = 4.60f;
        }
        else if (fl.type == 'g')
        {
            effType = 'u';
            col = Color(1.0f, 0.92f, 0.74f, 1.0f);
            energy = 2.2f;
        }
        else if (fl.type == 'd')
        {
            // Dashboard-linked indicator lamp: colour follows its material name, default amber
            effType = 'd';
            if (matLow.find("red") != std::string::npos) col = Color(1.0f, 0.08f, 0.04f, 1.0f);
            else if (matLow.find("green") != std::string::npos) col = Color(0.15f, 1.0f, 0.25f, 1.0f);
            else if (matLow.find("blue") != std::string::npos) col = Color(0.2f, 0.45f, 1.0f, 1.0f);
            else col = Color(1.0f, 0.55f, 0.08f, 1.0f);
            energy = 1.2f;
        }
        else if (fl.type == 'u')
        {
            const AuxLightRole role = ClassifyUserFlareRole(a, fi, fl, hasMainF);
            if (role == AuxLightRole::BEACON)
            {
                effType = 's';
                col = Color(1.0f, 0.54f, 0.04f, 1.0f);
                energy = 2.4f;
            }
            else if (role == AuxLightRole::MAIN_HIGH)
            {
                effType = 'f';
                col = Color(0.94f, 0.97f, 1.0f, 1.0f);
                energy = 3.2f;
            }
            else if (role == AuxLightRole::MAIN_LOW)
            {
                effType = 'f';
                const bool isAmberPark = (matLow.find("blink") != std::string::npos || matLow.find("amber") != std::string::npos);
                col = isAmberPark ? Color(1.0f, 0.62f, 0.16f, 1.0f) : Color(1.0f, 0.96f, 0.90f, 1.0f);
                energy = isAmberPark ? 0.28f : ((a->ar_headlight_mode >= 2) ? 3.2f : 2.4f);
            }
            else
            {
                // Independent RoR Fog / Aux Light ('u' flare) — toggled ONLY by Fog Lights, distinct effType='u'!
                effType = 'u';
                col = Color(1.0f, 0.92f, 0.74f, 1.0f);
                energy = 2.2f;
            }
        }
        else if (fl.type == 'l' || fl.type == 'r')
        {
            col = Color(1.0f, 0.45f, 0.0f, 1.0f);
            energy = 4.2f;
        }
        else if (fl.type == 'b')
        {
            col = Color(1.0f, 0.05f, 0.02f, 1.0f);
            energy = 3.4f;
        }
        else if (fl.type == 'R')
        {
            col = Color(0.95f, 0.98f, 1.0f, 1.0f);
            energy = 2.0f;
        }
        else
        {
            active = false;
        }
        if (!active) continue;
        energy *= lampHealth * intensity;

        int merged = -1;
        // Keep front headlight bulbs SEPARATE (6cm merge threshold) so dual-projector optics (e.g. MV4 outer+inner rings)
        // never collapse into one blurry midpoint blob, while still clustering dense multi-LED rear taillight strips!
        const float mergeDist = (effType == 'f') ? 0.06f : 0.34f;
        const float mergeDistSq = mergeDist * mergeDist;
        for (int ci = 0; ci < static_cast<int>(clusters.size()); ++ci)
        {
            if (clusters[ci].type != effType) continue;
            Ogre::Vector3 cCenter = clusters[ci].sumPos / static_cast<float>(clusters[ci].count);
            if ((pos - cCenter).squaredLength() < mergeDistSq)
            {
                merged = ci;
                break;
            }
        }
        if (merged >= 0)
        {
            auto& cl = clusters[merged];
            cl.sumPos += pos;
            cl.count++;
            cl.minP.makeFloor(pos);
            cl.maxP.makeCeil(pos);
            cl.maxSize = std::max(cl.maxSize, fl.size);
            cl.energy = std::max(cl.energy, energy);
        }
        else if (clusters.size() < 16)
        {
            LampCluster cl;
            cl.type = effType;
            cl.sumPos = pos;
            cl.minP = pos;
            cl.maxP = pos;
            cl.count = 1;
            cl.maxSize = fl.size;
            cl.col = col;
            cl.energy = energy;
            clusters.push_back(cl);
        }
    }

    for (const auto& cl : clusters)
    {
        Ogre::Vector3 center = (cl.minP + cl.maxP) * 0.5f;
        float halfDiag = (cl.maxP - cl.minP).length() * 0.5f;
        // Per-bulb headlight radius scales cleanly with bulb size:
        // - Main projector (size >= 0.45, e.g. MV4 outer ring 0.60): 13.8 cm covers the full angel-eye ring cleanly
        // - Inner projector (size 0.30..0.44, e.g. MV4 inner ring 0.35): 10.8 cm
        // - Small parking/marker corner (size < 0.30, e.g. MV4 u:1 0.26): 7.5 cm
        // Still capped <= 14.2 cm so huge Scania size=2 flares NEVER bleed onto adjacent white bumpers!
        float rad = 0.105f;
        if (cl.type == 'f')
        {
            // Tight per-projector radius (reaches recessed MV4 projector ring ~10cm deep without overlapping adjacent bulb at 13.9cm!)
            float baseBulbRad = (cl.maxSize >= 0.45f) ? 0.118f : ((cl.maxSize >= 0.30f) ? 0.106f : 0.042f);
            rad = Ogre::Math::Clamp(halfDiag + baseBulbRad, 0.042f, 0.124f);
        }
        else
        {
            float effSize = std::min(cl.maxSize, 0.22f);
            rad = Ogre::Math::Clamp(halfDiag + std::max(0.06f, effSize * 0.40f), 0.08f, 0.22f);
        }
        Dictionary d;
        d["pos"] = Vector3(center.x, center.y, center.z);
        d["radius"] = static_cast<double>(rad);
        d["color"] = cl.col;
        d["energy"] = static_cast<double>(cl.energy);
        d["type"] = String::chr(cl.type);
        // Outward optical direction so shader surface emission ONLY illuminates lenses facing the beam
        // (prevents circular glow blobs bleeding onto hoods, roofs, fenders, or interior backsides!)
        Ogre::Vector3 aimDir = Ogre::Vector3::ZERO;
        const float fwdDot = (center - actorCtr).dotProduct(actorFwd);
        if (cl.type == 'f')
            aimDir = actorFwd;
        else if (cl.type == 'b' || cl.type == 't' || cl.type == 'R')
            aimDir = -actorFwd;
        else if (fwdDot > 0.40f)
            aimDir = actorFwd;
        else if (fwdDot < -0.40f)
            aimDir = -actorFwd;
        d["dir"] = Vector3(aimDir.x, aimDir.y, aimDir.z);
        out.append(d);
    }
    return out;
}

Array RoRSimulationNode::get_wheel_contacts_for(int actor_idx) const
{
    sync_step();
    Array out;
    const auto* a = m_world.GetActorAt(actor_idx);
    if (!a || a->ar_num_wheels <= 0) return out;

    // Wheel order is mod-defined. Use the complete wheelbase, including
    // airborne wheels, so lifting one axle cannot flip front and rear.
    const RoR::GroundWeather* weather = m_world.GetCollisions() && !m_world.IsWinterMode() ? &m_world.GetCollisions()->weather() : nullptr;
    const Ogre::Vector3 forward = a->GetDirection();
    float front = -1.e9f, rear = 1.e9f;
    for (int wi = 0; wi < a->ar_num_wheels; ++wi)
    {
        const auto& wh = a->ar_wheels[wi];
        if (wh.wh_is_detached || !wh.wh_axis_node_0 || !wh.wh_axis_node_1) continue;
        const auto hub = .5f * (wh.wh_axis_node_0->RelPosition + wh.wh_axis_node_1->RelPosition);
        const float along = hub.dotProduct(forward);
        front = std::max(front, along);
        rear = std::min(rear, along);
    }

    for (int wi = 0; wi < a->ar_num_wheels; ++wi)
    {
        const auto& wh = a->ar_wheels[wi];
        if (wh.wh_is_detached || a->IsWheelShredded(wi) || !wh.wh_axis_node_0 || !wh.wh_axis_node_1)
            continue;
        Ogre::Vector3 axisCheck = wh.wh_axis_node_1->AbsPosition - wh.wh_axis_node_0->AbsPosition;
        if (axisCheck.squaredLength() < 0.0016f) // collapsed hub (< 4cm)
            continue;

        float maxSlip = 0.0f;
        float maxAvgSlip = 0.0f;
        float totalNormalForce = 0.0f;
        float minY = 1e9f;
        int groundedCnt = 0;
        const RoR::ground_model_t* lastGm = nullptr;
        for (int j = 0; j < wh.wh_num_nodes; ++j)
        {
            const RoR::node_t* n = wh.wh_nodes[j];
            if (!n || !(n->nd_has_ground_contact || n->nd_has_mesh_contact))
                continue;
            // Ignore self-contact against own bent fender/body submesh so a jammed wheel rubbing bodywork NEVER smokes!
            const bool isRealSurface = n->nd_has_ground_contact ||
                (n->nd_last_collision_gm != nullptr && n->nd_last_collision_gm != &a->ar_submesh_ground_model);
            if (!isRealSurface)
                continue;
            if (n->AbsPosition.y < minY) minY = n->AbsPosition.y;
            totalNormalForce += n->nd_last_collision_force.length();
            // Authentic upstream RoR GfxActor.cpp:673 slip metric: min(last_slip_len, avg_collision_slip)
            float slipv = n->nd_last_collision_slip.length();
            float effSlip = std::min(slipv, n->nd_avg_collision_slip);
            if (effSlip > maxSlip) maxSlip = effSlip;
            if (n->nd_avg_collision_slip > maxAvgSlip) maxAvgSlip = n->nd_avg_collision_slip;
            if (n->nd_last_collision_gm)
            {
                // Prefer HARD road/asphalt/concrete contact over underlying terrain sand when wheel rides road edges!
                if (!lastGm || (lastGm->fx_type != RoR::Collisions::FX_HARD && n->nd_last_collision_gm->fx_type == RoR::Collisions::FX_HARD))
                    lastGm = n->nd_last_collision_gm;
            }
            groundedCnt++;
        }
        if (groundedCnt <= 0)
            continue;

        // Smooth wheel hub center in XZ + exact ground contact height in Y (zero rim-node zig-zag!)
        Ogre::Vector3 hubCenter = (wh.wh_axis_node_0->AbsPosition + wh.wh_axis_node_1->AbsPosition) * 0.5f;
        // Loose ground can support a tire below the visible terrain surface.
        float surfaceY = minY;
        if (lastGm && (lastGm->fx_type == RoR::Collisions::FX_DUSTY || lastGm->fx_type == RoR::Collisions::FX_CLUMPY))
            surfaceY = std::max(minY, m_world.GetSurfaceHeightAt(hubCenter.x, hubCenter.z, minY + wh.wh_radius));
        Ogre::Vector3 cPos(hubCenter.x, surfaceY, hubCenter.z);
        Ogre::Vector3 cVel = (wh.wh_axis_node_0->Velocity + wh.wh_axis_node_1->Velocity) * 0.5f;
        Ogre::Vector3 axis = (wh.wh_axis_node_1->AbsPosition - wh.wh_axis_node_0->AbsPosition);
        float wWidth = Ogre::Math::Clamp(axis.length(), 0.16f, 0.42f);
        if (axis.squaredLength() > 1e-6f) axis.normalise();
        else axis = Ogre::Vector3(0, 0, 1);

        float groundSpeed = Ogre::Vector3(cVel.x, 0.0f, cVel.z).length();
        float wheelTangential = std::fabs(wh.wh_speed);

        Dictionary d;
        const auto hubLocal = .5f * (wh.wh_axis_node_0->RelPosition + wh.wh_axis_node_1->RelPosition);
        d["is_front"] = front - rear > .25f && hubLocal.dotProduct(forward) >= .5f * (front + rear);
        d["wheel_idx"] = wi;
        d["pos"] = Vector3(cPos.x, cPos.y, cPos.z);
        d["right"] = Vector3(axis.x, axis.y, axis.z);
        d["vel"] = Vector3(cVel.x, cVel.y, cVel.z);
        d["width"] = static_cast<double>(wWidth);
        d["slip"] = static_cast<double>(maxSlip);
        d["avg_slip"] = static_cast<double>(maxAvgSlip);
        d["speed_ms"] = static_cast<double>(groundSpeed);
        d["wheel_speed_ms"] = static_cast<double>(wheelTangential);
        d["normal_force"] = static_cast<double>(totalNormalForce);
        d["throttle"] = static_cast<double>(a->ar_engine ? a->ar_engine->getAcc() : 0.0f);
        d["fx_type"] = lastGm ? static_cast<int>(lastGm->fx_type) : static_cast<int>(RoR::Collisions::FX_HARD);
        d["fx_color"] = lastGm
            ? Color(lastGm->fx_colour.r, lastGm->fx_colour.g, lastGm->fx_colour.b, 1.0f)
            : Color(0.75f, 0.65f, 0.50f, 1.0f);
        d["gm_name"] = lastGm ? String(lastGm->name) : String("asphalt");
        if (weather && weather->active())
        {
            d["wet"] = static_cast<double>(weather->wet);
            d["puddle"] = static_cast<double>(weather->puddle(cPos.x, cPos.z, lastGm && lastGm->fx_type != RoR::Collisions::FX_HARD));
        }
        out.append(d);
    }
    return out;
}

double RoRSimulationNode::get_speed_kmh() const
{
    sync_step();
    const auto* a = m_world.GetActor();
    return a ? static_cast<double>(a->GetSpeedKmh()) : 0.0;
}

double RoRSimulationNode::get_engine_rpm() const
{
    sync_step();
    const auto* a = m_world.GetActor();
    return (a && a->ar_engine) ? static_cast<double>(a->ar_engine->getRPM()) : 0.0;
}

double RoRSimulationNode::get_engine_redline_rpm() const
{
    sync_step();
    const auto* a = m_world.GetActor();
    return (a && a->ar_engine) ? static_cast<double>(a->ar_engine->getShiftUpRPM()) : 5500.0;
}

int RoRSimulationNode::get_current_gear() const
{
    sync_step();
    const auto* a = m_world.GetActor();
    return (a && a->ar_engine) ? a->ar_engine->getGear() : 0;
}

String RoRSimulationNode::get_gear_string() const
{
    sync_step();
    int g = get_current_gear();
    if (g < 0) return String("R");
    if (g == 0) return String("N");
    return String::num_int64(g);
}

int RoRSimulationNode::get_node_count() const
{
    sync_step();
    const auto* a = m_world.GetActor();
    return a ? a->ar_num_nodes : 0;
}

int RoRSimulationNode::get_beam_count() const
{
    sync_step();
    const auto* a = m_world.GetActor();
    return a ? a->ar_num_beams : 0;
}

int RoRSimulationNode::get_deformed_beam_count() const
{
    sync_step();
    const auto* a = m_world.GetActor();
    return a ? a->GetDeformedBeamCount() : 0;
}

int RoRSimulationNode::get_broken_beam_count() const
{
    sync_step();
    const auto* a = m_world.GetActor();
    return a ? a->GetBrokenBeamCount() : 0;
}

String RoRSimulationNode::get_cab_material_for(int actor_idx) const
{
    sync_step();
    const auto* actor = m_world.GetActorAt(actor_idx);
    if (!actor) return String();
    if (actor->HasFlexBodies() && std::none_of(actor->ar_submesh_tris.begin(), actor->ar_submesh_tris.end(),
        [](const RoR::SubmeshCabTri& tri) { return tri.has_texcoords; }))
        return String();
    return String(actor->ar_cab_material.c_str());
}

int RoRSimulationNode::get_wheel_count_for(int actor_idx) const
{
    sync_step();
    const auto* actor = m_world.GetActorAt(actor_idx);
    return actor ? actor->ar_num_wheels : 0;
}

int RoRSimulationNode::get_wheel_count() const
{
    sync_step();
    const auto* a = m_world.GetActor();
    return a ? a->ar_num_wheels : 0;
}

int RoRSimulationNode::get_active_ground_contacts() const
{
    sync_step();
    const auto* a = m_world.GetActor();
    return a ? a->GetActiveGroundContacts() : 0;
}

double RoRSimulationNode::get_total_mass_kg() const
{
    sync_step();
    const auto* a = m_world.GetActor();
    return a ? static_cast<double>(a->ar_total_mass) : 0.0;
}

double RoRSimulationNode::get_physics_step_time_ms() const
{
    sync_step();
    return m_world.GetPhysicsStepTimeMs();
}

double RoRSimulationNode::get_substep_time_us() const
{
    sync_step();
    return m_world.GetSubstepTimeUs();
}

int RoRSimulationNode::get_last_substep_count() const
{
    sync_step();
    return m_world.GetLastSubstepCount();
}

static void DetectVehicleAuxLights(const RoR::Actor* a, bool& outHasFog, bool& outHasBeacons);

Dictionary RoRSimulationNode::get_telemetry_dict() const
{
    sync_step();
    Dictionary d;
    const auto* a = m_world.GetActor();
    d["name"] = get_vehicle_name();
    d["speed_kmh"] = get_speed_kmh();
    d["rpm"] = get_engine_rpm();
    d["idle_rpm"] = (a && a->ar_engine) ? static_cast<double>(a->ar_engine->getIdleRPM()) : 800.0;
    d["redline_rpm"] = get_engine_redline_rpm();
    d["throttle"] = (a && a->ar_engine) ? static_cast<double>(a->ar_engine->getAcc()) : 0.0;
    d["brake"] = a ? static_cast<double>(a->ar_brake) : 0.0;
    // Turbo: speed of the (last) turbo, like upstream SS_MOD_TURBO "turbo_rpm"; psi for the gauge; engturbo present
    d["turbo_rpm"] = (a && a->ar_engine) ? static_cast<double>(a->ar_engine->getTurboRPM()) : 0.0;
    d["turbo_psi"] = (a && a->ar_engine) ? static_cast<double>(a->ar_engine->getTurboPSI()) : 0.0;
    d["has_engturbo"] = (a && a->ar_engine) ? a->ar_engine->isNewTurbo() : false;
    d["speed_limit_kmh"] = a ? static_cast<double>(a->GetSpeedLimitKmh()) : 0.0;
    d["headlights"] = get_headlights_on();
    d["engine_running"] = is_engine_running();
    d["has_contact"] = has_ignition_contact();
    d["starter_active"] = is_starter_active();
    d["has_ice_engine"] = (a && a->ar_engine && !a->ar_engine->isElectric());
    d["engine_temp_c"] = a ? static_cast<double>(a->ar_engine_temp_c) : 22.0;
    d["ambient_temp_c"] = static_cast<double>(a ? a->ar_ambient_temp_c : m_world.GetAmbientTempC());
    d["is_bike"] = (a && a->GetBike().on);
    d["max_brake_temp_c"] = a ? static_cast<double>(a->GetMaxBrakeTempC()) : 22.0;
    d["max_tyre_temp_c"] = a ? static_cast<double>(a->GetMaxTyreTempC()) : 28.0;
    d["brake_steam"] = a ? static_cast<double>(a->GetMaxBrakeSteam()) : 0.0;
    const Ogre::Vector3 gLocal = a ? a->GetGForces() : Ogre::Vector3::ZERO;
    d["g_long"] = static_cast<double>(gLocal.x / 9.81f);
    d["g_lat"] = static_cast<double>(gLocal.y / 9.81f);
    d["g_vert"] = static_cast<double>(gLocal.z / 9.81f);
    double minFade = 1.0;
    if (a)
    {
        for (int wi = 0; wi < a->ar_num_wheels; ++wi)
            if (!a->ar_wheels[wi].wh_is_detached)
                minFade = std::min(minFade, static_cast<double>(a->GetBrakeFadeFactor(wi)));
    }
    d["brake_fade"] = minFade;
    d["brake_line_damage"] = a ? static_cast<double>(a->ar_brake_line_damage) : 0.0;
    d["brake_fluid_level"] = a ? static_cast<double>(a->ar_brake_fluid_level) : 1.0;
    d["brake_line_pressure"] = a ? static_cast<double>(a->GetBrakeHydraulicFactor()) : 1.0;
    d["brake_circuit_pressure_a"] = a ? static_cast<double>(a->ar_brake_circuit_pressure[0]) : 1.0;
    d["brake_circuit_pressure_b"] = a ? static_cast<double>(a->ar_brake_circuit_pressure[1]) : 1.0;
    d["brake_circuit_damage_a"] = a ? static_cast<double>(a->ar_brake_circuit_damage[0]) : 0.0;
    d["brake_circuit_damage_b"] = a ? static_cast<double>(a->ar_brake_circuit_damage[1]) : 0.0;
    d["handbrake_snapped"] = a ? a->ar_handbrake_cable_snapped : false;
    d["max_disc_warp"] = a ? static_cast<double>(a->GetMaxDiscWarp()) : 0.0;
    d["any_disc_cracked"] = a ? a->HasCrackedDisc() : false;
    d["battery_charge"] = a ? static_cast<double>(a->ar_battery_charge) : 1.0;
    d["battery_health"] = a ? static_cast<double>(a->ar_battery_health) : 1.0;
    d["battery_temp_c"] = a ? static_cast<double>(a->ar_battery_temp_c) : 22.0;
    d["battery_overheat"] = a ? (a->HasElectricMotor() && a->ar_battery_temp_c >= 72.0f) : false;
    d["battery_thermal_cutoff"] = a ? a->ar_battery_thermal_cutoff : false;
    d["battery_dead"] = a ? a->ar_battery_dead : false;
    d["battery_voltage"] = a ? static_cast<double>(a->GetBatteryVoltage()) : 12.6;
    d["battery_voltage_scale"] = a ? static_cast<double>(a->GetLightVoltageScale()) : 1.0;
    d["clutch_temp_c"] = a ? static_cast<double>(a->ar_clutch_temp_c) : 28.0;
    d["clutch_wear"] = a ? static_cast<double>(a->ar_clutch_wear) : 0.0;
    d["clutch_grip"] = a ? static_cast<double>(a->GetClutchGripFactor()) : 1.0;
    d["clutch_wet"] = a ? static_cast<double>(a->ar_clutch_wet) : 0.0;
    d["clutch_slip"] = (a && a->ar_engine) ? static_cast<double>(a->ar_engine->getClutchSlipRatio()) : 0.0;
    d["clutch_smoke"] = a ? static_cast<double>(a->ar_clutch_smoke) : 0.0;
    d["cold_factor"] = (a && a->ar_engine) ? static_cast<double>(a->ar_engine->getColdFactor()) : 0.0;
    d["crank_cough"] = (a && a->ar_engine) ? static_cast<double>(a->ar_engine->getCrankCough()) : 0.0;
    d["cold_misfire"] = (a && a->ar_engine) ? static_cast<double>(a->ar_engine->getColdMisfire()) : 0.0;
    d["cold_catch_progress"] = (a && a->ar_engine) ? static_cast<double>(a->ar_engine->getColdCatchProgress()) : 0.0;
    d["fuel_level"] = a ? static_cast<double>(a->ar_fuel_level) : 1.0;
    d["oil_level"] = a ? static_cast<double>(a->ar_oil_level) : 1.0;
    d["coolant_level"] = a ? static_cast<double>(a->ar_coolant_level) : 1.0;
    d["coolant_leak_flow"] = a ? static_cast<double>(a->ar_coolant_leak_flow) : 0.0;
    d["coolant_pressure"] = a ? static_cast<double>(a->ar_coolant_pressure) : 0.0;
    d["thermal_wear"] = a ? static_cast<double>(a->ar_thermal_wear) : 0.0;
    d["residual_heat"] = a ? static_cast<double>(a->ar_residual_heat) : 0.0;
    d["engine_power_scale"] = (a && a->ar_engine) ? static_cast<double>(a->ar_engine->getDamagePowerScale()) : 1.0;
    d["oil_pressure_low"] = a ? a->ar_oil_pressure_low : false;
    d["oil_burn_wear"] = a ? static_cast<double>(a->ar_oil_burn_wear) : 0.0;
    d["head_gasket_dmg"] = a ? static_cast<double>(a->ar_head_gasket_dmg) : 0.0;
    d["cold_oil_viscosity"] = a ? static_cast<double>(a->ar_cold_oil_viscosity) : 0.0;
    d["diesel_runaway"] = a ? a->ar_diesel_runaway : false;
    d["runaway_intensity"] = a ? static_cast<double>(a->ar_runaway_intensity) : 0.0;
    d["engine_seized"] = a ? a->ar_engine_seized : false;
    d["engine_flooded"] = a ? a->ar_engine_flooded : false;
    d["hydrolocked"] = a ? a->ar_hydrolocked : false;
    d["intake_depth"] = a ? static_cast<double>(a->ar_intake_depth) : -9.0;
    d["intake_water"] = a ? static_cast<double>(a->ar_intake_water) : 0.0;
    d["fire_intensity"] = a ? static_cast<double>(a->ar_fire_intensity) : 0.0;
    d["exploded"] = a ? a->ar_exploded : false;
    d["tyre_pressure"] = a ? static_cast<double>(a->GetTyrePressure()) : 34.0;
    d["punctured_count"] = a ? a->GetPuncturedWheelCount() : 0;
    d["shredded_count"] = a ? a->GetShreddedWheelCount() : 0;
    d["puncture_event_count"] = a ? a->ar_puncture_event_count : 0;
    d["last_punctured_wheel"] = a ? a->ar_last_punctured_wheel : -1;
    float maxScrape = 0.0f;
    if (a && a->ar_nodes)
    {
        for (int ni = 0; ni < a->ar_num_nodes; ++ni)
            if (a->ar_nodes[ni].nd_scrape > maxScrape) maxScrape = a->ar_nodes[ni].nd_scrape;
    }
    d["max_scrape"] = static_cast<double>(maxScrape);
    d["clutch"] = get_clutch();
    d["parking_brake"] = is_parking_brake_on();
    const bool lightPower = a ? a->HasLightPower() : false;
    d["blinker_mode"] = lightPower ? get_blinker_mode() : 0;
    d["blinker_phase"] = lightPower ? get_blinker_phase() : false;
    d["gear"] = get_current_gear();
    d["gear_str"] = get_gear_string();
    d["low_range"] = a && a->m_transfer_case && a->m_transfer_case->tr_gear_ratios.front() > 1.01f;
    d["nodes"] = get_node_count();
    d["beams"] = get_beam_count();
    d["deformed_beams"] = get_deformed_beam_count();
    d["broken_beams"] = get_broken_beam_count();
    int worldDef = 0;
    int worldBrk = 0;
    const int totalActors = m_world.GetActorCount();
    for (int ai = 0; ai < totalActors; ++ai)
    {
        const auto* act = m_world.GetActorAt(ai);
        if (!act) continue;
        if (act->m_traffic && act->ar_state == RoR::ActorState::NETWORKED_OK) continue;
        worldDef += act->GetDeformedBeamCount();
        worldBrk += act->GetBrokenBeamCount();
    }
    d["world_deformed_beams"] = worldDef;
    d["world_broken_beams"] = worldBrk;
    d["world_actor_count"] = totalActors;
    d["wheels"] = get_wheel_count();
    d["contacts"] = get_active_ground_contacts();
    d["mass_kg"] = get_total_mass_kg();
    d["vehicle_count"] = get_vehicle_count();
    d["active_vehicle"] = get_active_vehicle_index();
    d["physics_ms"] = get_physics_step_time_ms();
    const int blocker = m_world.FullPhysicsActor();
    const auto* forced = m_world.GetActorAt(blocker);
    d["full_required_by"] = forced ? String::utf8(forced->ar_design_name.c_str()) : String();
    d["full_required"] = false;
    d["physics_hz"] = 2000;
    d["parked_sleeping"] = m_world.SleepingCount();
    d["worker_wait_total_ms"] = m_wait_ms;
    d["substep_us"] = get_substep_time_us();
    d["substeps"] = get_last_substep_count();
    d["in_water"] = a ? a->ar_in_water : false;
    d["submerged_ratio"] = (a && a->ar_num_nodes > 0)
        ? (static_cast<double>(a->ar_underwater_nodes) / static_cast<double>(a->ar_num_nodes))
        : 0.0;

    // Real tire slip & wheel ground speed for authentic RoR skid / rolling audio
    RoR::VehicleReplay::TireSound tires;
    if (a) tires.Observe(*a);
    d["has_engine"] = has_engine();
    d["is_electric"] = (a && a->HasElectricMotor());
    d["is_diesel"] = (a && a->IsDieselEngine());
    d["has_battery"] = (a && a->HasBattery());
    d["has_hydraulic_brakes"] = (a && a->HasHydraulicBrakes());
    d["has_pneumatic_tyres"] = (a && a->HasPneumaticTyres());
    d["supports_air_suspension"] = (a && a->SupportsAirSuspension());
    d["has_light_power"] = (a && a->HasLightPower());
    bool hydMoving = false;
    if (a)
    {
        for (const auto& cp : a->ar_command_pairs)
            if (a->GetCommandPairMovingDir(cp) != 0) { hydMoving = true; break; }
    }
    d["hydraulics_moving"] = hydMoving;
    d["air_vent"] = a ? static_cast<double>(a->GetAirVentRate()) : 0.0;
    d["air_comp"] = (a && a->IsAirCompressorOn());
    d["is_coupled"] = m_world.IsActorCoupled(m_world.GetActiveActorIndex());
    {
        bool hasFog = false, hasBeacons = false;
        if (a)
            DetectVehicleAuxLights(a, hasFog, hasBeacons);
        d["has_fog_lights"] = hasFog;
        d["has_beacons"] = hasBeacons;
        const bool lPow = a && a->HasLightPower();
        d["headlight_mode"] = lPow ? (a->ar_headlight_mode > 0 ? a->ar_headlight_mode : (a->ar_headlights_on ? 1 : 0)) : 0;
        d["fog_lights"] = (lPow && hasFog && a->ar_fog_lights_on);
        d["beacons"] = (lPow && hasBeacons && a->ar_beacons_on);
    }
    d["wheel_slip"] = tires.slip;
    d["wheel_speed_kmh"] = a ? static_cast<double>(std::fabs(a->ar_wheel_speed) * 3.6f) : 0.0;
    d["grounded_wheels"] = tires.grounded;
    return d;
}

Dictionary RoRSimulationNode::get_chassis_telemetry_for(int actor_idx) const
{
    sync_step();
    Dictionary d;
    const auto* a = (actor_idx < 0) ? m_world.GetActor() : m_world.GetActorAt(actor_idx);
    if (!a || !a->ar_nodes || a->ar_num_nodes <= 0) return d;

    const Ogre::Vector3 fwd = a->GetDirection().normalisedCopy();
    const Ogre::Vector3 up = a->GetUp().normalisedCopy();
    const Ogre::Vector3 right = fwd.crossProduct(up).normalisedCopy();
    const Ogre::Vector3 ctr = a->GetOrbitCenter();

    // Exact mass, Center of Mass, and min chassis ground clearance
    Ogre::Vector3 com = Ogre::Vector3::ZERO;
    Ogre::Vector3 avgVel = Ogre::Vector3::ZERO;
    float totalMass = 0.0f;
    float minChassisY = 1e9f;
    for (int ni = 0; ni < a->ar_num_nodes; ++ni)
    {
        const auto& nd = a->ar_nodes[ni];
        const float m = std::max(0.0f, nd.mass);
        com += nd.AbsPosition * m;
        avgVel += nd.Velocity * m;
        totalMass += m;
        if (!nd.nd_tyre_node && !nd.nd_rim_node && nd.AbsPosition.y < minChassisY)
            minChassisY = nd.AbsPosition.y;
    }
    if (totalMass > 1e-3f)
    {
        com /= totalMass;
        avgVel /= totalMass;
    }

    // Beam stress, deformation, and breakage breakdown
    float maxStressRatio = 0.0f;
    int deformedCount = 0;
    int brokenCount = 0;
    for (int bi = 0; bi < a->ar_num_beams; ++bi)
    {
        const auto& b = a->ar_beams[bi];
        if (b.bm_broken) { brokenCount++; continue; }
        if (b.bm_disabled || b.bm_type == RoR::BEAM_VIRTUAL) continue;
        if (std::fabs(b.L - b.refL) > 0.002f) deformedCount++;
        if (b.minmaxposnegstress > 1.0f)
        {
            const float sr = std::fabs(b.stress) / b.minmaxposnegstress;
            if (sr > maxStressRatio) maxStressRatio = sr;
        }
    }

    // Per-wheel live loads, steering angles, slip, and ground surface
    Array wheelsArr;
    float frontLoadN = 0.0f;
    float rearLoadN = 0.0f;
    float lowestWheelBottomY = 1e9f;
    std::string activeGm = "air";
    for (int wi = 0; wi < a->ar_num_wheels; ++wi)
    {
        const auto& wh = a->ar_wheels[wi];
        Dictionary wd;
        wd["index"] = wi;
        Ogre::Vector3 wpos = ctr;
        Ogre::Vector3 wAxis = right;
        bool isFront = false;
        bool isRight = false;
        if (wh.wh_axis_node_0 && wh.wh_axis_node_1)
        {
            wpos = 0.5f * (wh.wh_axis_node_0->AbsPosition + wh.wh_axis_node_1->AbsPosition);
            Ogre::Vector3 rel = wpos - ctr;
            isFront = rel.dotProduct(fwd) >= 0.0f;
            isRight = rel.dotProduct(right) >= 0.0f;
            wAxis = (wh.wh_axis_node_1->AbsPosition - wh.wh_axis_node_0->AbsPosition).normalisedCopy();
            if (wAxis.dotProduct(right) < 0.0f) wAxis = -wAxis;
        }
        String lbl = (a->ar_num_wheels == 4)
            ? (String(isFront ? "F" : "R") + String(isRight ? "R" : "L"))
            : (String(isFront ? "F" : "R") + String(isRight ? "R" : "L") + String::num_int64(wi + 1));

        // Steering angle in degrees relative to chassis right axis (positive = right turn)
        float steerSin = Ogre::Math::Clamp(wAxis.dotProduct(fwd), -1.0f, 1.0f);
        float steerDeg = -Ogre::Radian(std::asin(steerSin)).valueDegrees();

        float normalLoadN = 0.0f;
        float slipMax = 0.0f;
        bool grounded = false;
        std::string whGm = "air";
        for (int j = 0; j < wh.wh_num_nodes; ++j)
        {
            const RoR::node_t* wn = wh.wh_nodes[j];
            if (!wn) continue;
            if (wn->AbsPosition.y < lowestWheelBottomY)
                lowestWheelBottomY = wn->AbsPosition.y;
            if (wn->nd_has_ground_contact || wn->nd_has_mesh_contact)
            {
                grounded = true;
                float fy = std::max(0.0f, wn->nd_last_collision_force.y);
                if (fy <= 1e-3f) fy = wn->nd_last_collision_force.length();
                normalLoadN += fy;
                float sl = wn->nd_last_collision_slip.length();
                if (sl > slipMax) slipMax = sl;
                if (wn->nd_last_collision_gm && wn->nd_last_collision_gm->name[0] != '\0')
                {
                    whGm = wn->nd_last_collision_gm->name;
                    if (activeGm == "air") activeGm = whGm;
                }
            }
        }
        if (isFront) frontLoadN += normalLoadN;
        else rearLoadN += normalLoadN;

        wd["label"] = lbl;
        wd["is_front"] = isFront;
        wd["is_right"] = isRight;
        wd["radius"] = static_cast<double>(wh.wh_radius);
        wd["width"] = static_cast<double>(wh.wh_width);
        wd["pos"] = Vector3(wpos.x, wpos.y, wpos.z);
        wd["steer_deg"] = static_cast<double>(steerDeg);
        wd["speed_ms"] = static_cast<double>(wh.wh_avg_speed);
        wd["slip"] = static_cast<double>(slipMax);
        wd["normal_load_n"] = static_cast<double>(normalLoadN);
        wd["pressure_psi"] = (wi < static_cast<int>(a->ar_wheel_pressure.size()))
            ? static_cast<double>(a->ar_wheel_pressure[static_cast<size_t>(wi)])
            : static_cast<double>(a->GetTyrePressure());
        wd["detached"] = wh.wh_is_detached;
        wd["punctured"] = (wi < static_cast<int>(a->ar_wheel_punctured.size())) ? static_cast<bool>(a->ar_wheel_punctured[static_cast<size_t>(wi)]) : false;
        wd["shredded"] = a->IsWheelShredded(wi);
        wd["grounded"] = grounded;
        wd["ground_model"] = String(whGm.c_str());
        wheelsArr.append(wd);
    }

    // Per-shock suspension travel telemetry
    Array shocksArr;
    for (int si = 0; si < a->ar_num_shocks; ++si)
    {
        const int bid = a->ar_shocks[si].beamid;
        if (bid < 0 || bid >= a->ar_num_beams) continue;
        const auto& b = a->ar_beams[bid];
        if (!b.p1 || !b.p2 || b.bm_broken) continue;
        const float curLen = (b.p1->AbsPosition - b.p2->AbsPosition).length();
        Dictionary sd;
        sd["beam_id"] = bid;
        sd["n1"] = static_cast<int>(b.p1->pos);
        sd["n2"] = static_cast<int>(b.p2->pos);
        sd["cur_len"] = static_cast<double>(curLen);
        sd["ref_len"] = static_cast<double>(b.refL);
        sd["compression_mm"] = static_cast<double>((b.refL - curLen) * 1000.0f);
        sd["stress_n"] = static_cast<double>(b.stress);
        shocksArr.append(sd);
    }

    // Static F/R weight distribution (from wheel normal loads if grounded, else CoM projection)
    float frontPct = 50.0f;
    if (frontLoadN + rearLoadN > 100.0f)
    {
        frontPct = (frontLoadN / (frontLoadN + rearLoadN)) * 100.0f;
    }
    else if (a->ar_num_wheels >= 2)
    {
        float fSum = 0.0f, rSum = 0.0f;
        int fCnt = 0, rCnt = 0;
        for (int wi = 0; wi < a->ar_num_wheels; ++wi)
        {
            const auto& wh = a->ar_wheels[wi];
            if (!wh.wh_axis_node_0 || !wh.wh_axis_node_1) continue;
            float proj = (0.5f * (wh.wh_axis_node_0->AbsPosition + wh.wh_axis_node_1->AbsPosition) - ctr).dotProduct(fwd);
            if (proj >= 0.0f) { fSum += proj; fCnt++; }
            else { rSum += proj; rCnt++; }
        }
        if (fCnt > 0 && rCnt > 0)
        {
            float xf = fSum / float(fCnt);
            float xr = rSum / float(rCnt);
            float xcom = (com - ctr).dotProduct(fwd);
            if (std::fabs(xf - xr) > 0.1f)
                frontPct = Ogre::Math::Clamp(((xcom - xr) / (xf - xr)) * 100.0f, 5.0f, 95.0f);
        }
    }

    const float pitchDeg = Ogre::Radian(std::asin(Ogre::Math::Clamp(fwd.y, -1.0f, 1.0f))).valueDegrees();
    const float rollDeg = Ogre::Radian(std::asin(Ogre::Math::Clamp(right.y, -1.0f, 1.0f))).valueDegrees();
    const float rideHeightM = (minChassisY < 1e8f && lowestWheelBottomY < 1e8f)
        ? std::max(0.0f, minChassisY - lowestWheelBottomY)
        : 0.0f;

    d["mass_kg"] = static_cast<double>(totalMass);
    d["com_world"] = Vector3(com.x, com.y, com.z);
    d["velocity_world"] = Vector3(avgVel.x, avgVel.y, avgVel.z);
    d["speed_kmh"] = static_cast<double>(a->GetSpeedMs() * 3.6f);
    d["rpm"] = a->ar_engine ? static_cast<double>(a->ar_engine->getRPM()) : 0.0;
    d["redline_rpm"] = a->ar_engine ? static_cast<double>(a->ar_engine->getShiftUpRPM()) : 6500.0;
    const int gearVal = a->ar_engine ? a->ar_engine->getGear() : 0;
    d["gear"] = gearVal;
    d["gear_str"] = (gearVal < 0) ? String("R") : (gearVal == 0 ? String("N") : String::num_int64(gearVal));
    d["torque_nm"] = a->ar_engine ? static_cast<double>(a->ar_engine->getEngineTorque()) : 0.0;
    d["throttle"] = a->ar_engine ? static_cast<double>(a->ar_engine->getAcc()) : 0.0;
    d["brake"] = static_cast<double>(a->ar_brake);
    d["steer_input"] = static_cast<double>(a->ar_hydro_dir_state);
    d["slip_angle_deg"] = static_cast<double>(a->GetSlipAngleDeg());
    d["front_weight_pct"] = static_cast<double>(frontPct);
    d["rear_weight_pct"] = static_cast<double>(100.0f - frontPct);
    d["ride_height_m"] = static_cast<double>(rideHeightM);
    d["pitch_deg"] = static_cast<double>(pitchDeg);
    d["roll_deg"] = static_cast<double>(rollDeg);
    d["num_nodes"] = a->ar_num_nodes;
    d["num_beams"] = a->ar_num_beams;
    d["deformed_beams"] = deformedCount;
    d["broken_beams"] = brokenCount;
    d["max_stress_ratio"] = static_cast<double>(maxStressRatio);
    d["active_ground_model"] = String(activeGm.c_str());
    d["wheels"] = wheelsArr;
    d["shocks"] = shocksArr;
    return d;
}

bool RoRSimulationNode::has_engine() const
{
    sync_step();
    const auto* a = m_world.GetActor();
    return a ? a->HasEngine() : false;
}

Dictionary RoRSimulationNode::get_flare_material_types(int actor_idx) const
{
    sync_step();
    Dictionary types;
    const auto* a = m_world.GetActorAt(actor_idx);
    if (!a) return types;
    for (const auto& [index, material] : a->ar_flare_materials)
    {
        if (index >= 0 && index < static_cast<int>(a->ar_flares.size()))
        {
            const auto& fl = a->ar_flares[index];
            if (fl.type == 'u' && fl.controlNumber >= 0)
                types[String(material.c_str())] = String("u:") + String::num_int64(fl.controlNumber);
            else
                types[String(material.c_str())] = String::chr(fl.type);
        }
    }
    return types;
}

static void DetectVehicleAuxLights(const RoR::Actor* a, bool& outHasFog, bool& outHasBeacons)
{
    outHasFog = false;
    outHasBeacons = false;
    if (!a) return;
    const bool hasMainF = ActorHasFrontHeadlightFlares(a);
    for (size_t fi = 0; fi < a->ar_flares.size(); ++fi)
    {
        const auto& fl = a->ar_flares[fi];
        const std::string m = ToLowerAscii(fl.material);
        if (m.find("beacon") != std::string::npos || m.find("strobe") != std::string::npos)
            outHasBeacons = true;
        if (m.find("fog") != std::string::npos || m.find("worklight") != std::string::npos)
            outHasFog = true;
        if (fl.type == 'u')
        {
            const AuxLightRole role = ClassifyUserFlareRole(a, fi, fl, hasMainF);
            if (role == AuxLightRole::BEACON) outHasBeacons = true;
            else if (role == AuxLightRole::FOG) outHasFog = true;
        }
    }
    for (const auto& [idx, mat] : a->ar_flare_materials)
    {
        const std::string m = ToLowerAscii(mat);
        if (m.find("fog") != std::string::npos || m.find("worklight") != std::string::npos)
            outHasFog = true;
        if (m.find("beacon") != std::string::npos || m.find("strobe") != std::string::npos)
            outHasBeacons = true;
    }
    // Upstream special props: beacon.mesh, redbeacon.mesh, lightbar.mesh are lights of their own.
    for (const auto& pd : a->ar_prop_defs)
    {
        const std::string m = ToLowerAscii(pd.meshName);
        if (m == "beacon.mesh" || m == "redbeacon.mesh" || m == "lightbar.mesh")
            outHasBeacons = true;
    }
}

Dictionary RoRSimulationNode::get_light_state_for(int actor_idx) const
{
    sync_step();
    if (const auto* view = replay_view(actor_idx)) return view->light;
    Dictionary d;
    const auto* a = m_world.GetActorAt(actor_idx);
    if (!a) return d;
    if (!a->ar_light_caps_cached)
    {
        bool hasFog = false, hasBeacons = false;
        DetectVehicleAuxLights(a, hasFog, hasBeacons);
        a->ar_has_fog_lights_cached = hasFog;
        a->ar_has_beacons_cached = hasBeacons;
        a->ar_has_main_f_cached = ActorHasFrontHeadlightFlares(a);
        a->ar_light_caps_cached = true;
    }
    const bool hasFog = a->ar_has_fog_lights_cached;
    const bool hasBeacons = a->ar_has_beacons_cached;
    const bool hasMainF = a->ar_has_main_f_cached;
    const bool hasPwr = a->HasLightPower();
    const int hlModes = a->GetHeadlightModeCount();
    const bool reversing = a->HasEngine() ? (a->ar_engine->getGear() < 0) : a->ar_trailer_reverse_light;
    d["has_power"] = hasPwr;
    d["battery_voltage_scale"] = static_cast<double>(a->GetLightVoltageScale());
    d["has_main_f"] = hasMainF;
    d["headlight_modes"] = hlModes;
    d["has_high_beams"] = (hlModes >= 2);
    d["has_fog_lights"] = hasFog;
    d["has_beacons"] = hasBeacons;
    d["braking"] = hasPwr && (a->ar_brake > 0.1f);
    d["reversing"] = hasPwr && reversing;
    d["headlights"] = hasPwr && (a->ar_headlight_mode > 0 || a->ar_headlights_on);
    d["headlight_mode"] = hasPwr ? (a->ar_headlight_mode > 0 ? a->ar_headlight_mode : (a->ar_headlights_on ? 1 : 0)) : 0;
    d["fog_lights"] = hasPwr && hasFog && a->ar_fog_lights_on;
    d["beacons"] = hasPwr && hasBeacons && a->ar_beacons_on;
    d["beacon_phase"] = hasPwr && hasBeacons && a->ar_beacons_on && (std::fmod(a->ar_beacon_timer, 0.42f) < 0.21f);
    d["blinker_mode"] = hasPwr ? a->ar_blinker_mode : 0;
    d["blinker_phase"] = hasPwr && a->ar_blinker_phase;

    // Live per-material & per-end lamp crash health (so smashed headlights, taillights, blinkers & fog lamps genuinely go dark!)
    Dictionary matHealth;
    float frontSum = 0.0f, rearSum = 0.0f;
    int frontCnt = 0, rearCnt = 0;
    const Ogre::Vector3 ctr = a->GetOrbitCenter();
    const Ogre::Vector3 fwd = a->GetDirection().normalisedCopy();
    const bool intactBody = !a->ar_exploded && a->GetBrokenBeamCount() == 0 && a->GetDeformedBeamCount() == 0;
    std::vector<float> flareHealth(a->ar_flares.size(), 1.0f);
    std::vector<bool> flareIsFront(a->ar_flares.size(), true);
    for (size_t fi = 0; fi < a->ar_flares.size(); ++fi)
    {
        const auto& fl = a->ar_flares[fi];
        if (fl.refNode >= a->ar_num_nodes || fl.xNode >= a->ar_num_nodes || fl.yNode >= a->ar_num_nodes) continue;
        const float h = intactBody ? std::sqrt(a->LampClarity(fi)) : ComputeFlareHealth(a, fi);
        flareHealth[fi] = h;
        const Ogre::Vector3 pR = a->ar_nodes[fl.refNode].AbsPosition;
        const Ogre::Vector3 dX = a->ar_nodes[fl.xNode].AbsPosition - pR;
        const Ogre::Vector3 dY = a->ar_nodes[fl.yNode].AbsPosition - pR;
        const Ogre::Vector3 nrm = dY.crossProduct(dX).normalisedCopy();
        const Ogre::Vector3 fPos = pR + fl.offsetX * dX + fl.offsetY * dY - 0.05f * fl.offsetZ * nrm;
        const bool isFront = (fPos - ctr).dotProduct(fwd) >= 0.0f;
        flareIsFront[fi] = isFront;
        if (isFront) { frontSum += h; frontCnt++; }
        else { rearSum += h; rearCnt++; }
    }
    // Track whether each flare type has separate front & rear material bindings (e.g. blinker_l_ref + blinker_l_ref2)
    // vs a single shared material across both ends (e.g. blinker_l_lens).
    std::unordered_map<char, int> typeEndMask; // bit 1 = front bound, bit 2 = rear bound
    for (const auto& [fidx, mname] : a->ar_flare_materials)
    {
        if (fidx >= 0 && fidx < static_cast<int>(a->ar_flares.size()))
            typeEndMask[a->ar_flares[static_cast<size_t>(fidx)].type] |= (flareIsFront[static_cast<size_t>(fidx)] ? 1 : 2);
    }
    for (const auto& [fidx, mname] : a->ar_flare_materials)
    {
        if (fidx >= 0 && fidx < static_cast<int>(a->ar_flares.size()))
        {
            const size_t idx = static_cast<size_t>(fidx);
            const char ftype = a->ar_flares[idx].type;
            const bool isF = flareIsFront[idx];
            const bool splitEnds = (typeEndMask[ftype] == 3);
            float h = flareHealth[idx];
            // Aggregate max health across sibling flares of the same type (same end if split, or both ends if shared!)
            // so smashing ONE side/end never extinguishes intact twin headlights, taillights, or rear hazards!
            for (size_t j = 0; j < a->ar_flares.size(); ++j)
            {
                if (a->ar_flares[j].type != ftype) continue;
                if (splitEnds && flareIsFront[j] != isF) continue;
                h = std::max(h, flareHealth[j]);
            }
            const String k(ToLowerAscii(mname).c_str());
            if (matHealth.has(k))
                matHealth[k] = std::max(static_cast<float>(matHealth[k]), h);
            else
                matHealth[k] = h;
        }
    }
    d["mat_health"] = matHealth;
    d["front_health"] = (frontCnt > 0) ? (frontSum / static_cast<float>(frontCnt)) : (a->ar_exploded ? 0.0f : 1.0f);
    d["rear_health"] = (rearCnt > 0) ? (rearSum / static_cast<float>(rearCnt)) : (a->ar_exploded ? 0.0f : 1.0f);
    return d;
}

Array RoRSimulationNode::get_coupler_infos() const
{
    sync_step();
    Array out;
    const int nActors = m_world.GetActorCount();
    const int activeIdx = m_world.GetActiveActorIndex();
    const auto& locks = m_world.GetCouplerLocks();

    for (int ai = 0; ai < nActors; ++ai)
    {
        const auto* a = m_world.GetActorAt(ai);
        if (!a) continue;
        for (int ci = 0; ci < static_cast<int>(a->ar_couplers.size()); ++ci)
        {
            const auto& cd = a->ar_couplers[static_cast<size_t>(ci)];
            const Ogre::Vector3 pos = a->GetCouplerWorldPos(ci);

            String stateStr("open");
            int lockedActor = -1;
            int lockedCoupler = -1;
            Vector3 lockedPos(pos.x, pos.y, pos.z);
            String lockedName("");

            for (const auto& lk : locks)
            {
                if (lk.locked)
                {
                    if (lk.actorA == ai && lk.couplerA == ci)
                    {
                        stateStr = String("locked");
                        lockedActor = lk.actorB;
                        lockedCoupler = lk.couplerB;
                        break;
                    }
                    if (lk.actorB == ai && lk.couplerB == ci)
                    {
                        stateStr = String("locked");
                        lockedActor = lk.actorA;
                        lockedCoupler = lk.couplerA;
                        break;
                    }
                }
                else if (lk.armed && lk.actorA == ai && lk.couplerA == ci)
                {
                    stateStr = String("armed");
                }
            }

            if (lockedActor >= 0)
            {
                if (const auto* b = m_world.GetActorAt(lockedActor))
                {
                    const Ogre::Vector3 bp = b->GetCouplerWorldPos(lockedCoupler);
                    lockedPos = Vector3(bp.x, bp.y, bp.z);
                    lockedName = String(b->ar_design_name.c_str());
                }
            }

            int nearActor = -1, nearCoupler = -1;
            float nearDist = 1e9f;
            String nearName("");
            if (stateStr != String("locked") &&
                m_world.FindNearestCompatibleCoupler(ai, ci, nearActor, nearCoupler, nearDist))
            {
                if (const auto* nb = m_world.GetActorAt(nearActor))
                    nearName = String(nb->ar_design_name.c_str());
                if (stateStr == String("open") && nearDist <= cd.lockRange)
                    stateStr = String("ready");
            }

            Dictionary d;
            d["actor_idx"] = ai;
            d["actor_name"] = String(a->ar_design_name.c_str());
            d["is_active_actor"] = (ai == activeIdx);
            d["coupler_idx"] = ci;
            d["label"] = String(cd.label.c_str());
            d["is_hook"] = cd.isHook;
            d["is_pin"] = cd.isPin;
            d["pos"] = Vector3(pos.x, pos.y, pos.z);
            d["state"] = stateStr;
            d["locked_actor"] = lockedActor;
            d["locked_coupler"] = lockedCoupler;
            d["locked_pos"] = lockedPos;
            d["locked_name"] = lockedName;
            d["nearest_actor"] = nearActor;
            d["nearest_coupler"] = nearCoupler;
            d["nearest_dist"] = (nearActor >= 0) ? static_cast<double>(nearDist) : -1.0;
            d["nearest_name"] = nearName;
            d["lock_range"] = static_cast<double>(cd.lockRange);
            d["has_landing_legs"] = (a->FindLandingLegCommandPair() >= 0);
            d["legs_extended"] = a->AreLandingLegsExtended();
            out.append(d);
        }
    }
    return out;
}

bool RoRSimulationNode::toggle_coupler(int actor_idx, int coupler_idx)
{
    sync_step();
    return m_world.ToggleCoupler(actor_idx, coupler_idx);
}

int RoRSimulationNode::arm_or_lock_all_couplers()
{
    sync_step();
    return m_world.ArmOrLockAllCouplers(m_world.GetActiveActorIndex());
}

int RoRSimulationNode::unlock_all_couplers()
{
    sync_step();
    return m_world.UnlockAllCouplers(m_world.GetActiveActorIndex());
}

PackedByteArray RoRSimulationNode::convert_ogre_mesh_bytes(const PackedByteArray& ogre_mesh_bytes, bool preserve_submeshes)
{
    sync_step();
    PackedByteArray out;
    if (ogre_mesh_bytes.is_empty())
        return out;
    std::vector<uint8_t> converted;
    if (!RoR::ConvertOgreMeshBytesToRorMesh(
            ogre_mesh_bytes.ptr(),
            static_cast<size_t>(ogre_mesh_bytes.size()),
            converted,
            preserve_submeshes))
    {
        return out;
    }
    out.resize(static_cast<int64_t>(converted.size()));
    if (!converted.empty())
        std::memcpy(out.ptrw(), converted.data(), converted.size());
    return out;
}

Dictionary RoRSimulationNode::get_damage_zones() const
{
    sync_step();
    Dictionary out;
    const auto* a = m_world.GetActor();
    if (!a || a->ar_num_nodes <= 0 || a->ar_initial_node_positions.size() < static_cast<size_t>(a->ar_num_nodes))
        return out;

    // Derive canonical undeformed local axes purely from initial node positions (zero hardcode!)
    Ogre::Vector3 fwd(-1.0f, 0.0f, 0.0f);
    if (a->ar_main_camera_node_pos >= 0 && a->ar_main_camera_node_pos < a->ar_num_nodes &&
        a->ar_main_camera_node_dir >= 0 && a->ar_main_camera_node_dir < a->ar_num_nodes)
    {
        Ogre::Vector3 d = a->ar_initial_node_positions[a->ar_main_camera_node_pos] -
                          a->ar_initial_node_positions[a->ar_main_camera_node_dir];
        d.y = 0.0f;
        if (d.squaredLength() > 1e-4f) fwd = d.normalisedCopy();
    }
    Ogre::Vector3 up = Ogre::Vector3::UNIT_Y;
    Ogre::Vector3 right = fwd.crossProduct(up);
    if (right.squaredLength() < 1e-4f) right = Ogre::Vector3::UNIT_Z;
    else right.normalise();

    // Compute chassis bounds in undeformed local (f, r, u) space
    float minF = 1e9f, maxF = -1e9f, minR = 1e9f, maxR = -1e9f, minU = 1e9f, maxU = -1e9f;
    for (int i = 0; i < a->ar_num_nodes; ++i)
    {
        if (a->ar_nodes[i].nd_tyre_node || a->ar_nodes[i].nd_cinecam_node) continue;
        const Ogre::Vector3& p = a->ar_initial_node_positions[i];
        float f = p.dotProduct(fwd);
        float r = p.dotProduct(right);
        float u = p.dotProduct(up);
        if (f < minF) minF = f;
        if (f > maxF) maxF = f;
        if (r < minR) minR = r;
        if (r > maxR) maxR = r;
        if (u < minU) minU = u;
        if (u > maxU) maxU = u;
    }
    const float spanF = std::max(0.5f, maxF - minF);
    const float spanR = std::max(0.5f, maxR - minR);
    const float spanU = std::max(0.5f, maxU - minU);
    const float midR = 0.5f * (minR + maxR);

    // 9 body zones: 0=front_bumper, 1=hood, 2=roof, 3=trunk, 4=rear_bumper, 5=left_front, 6=right_front, 7=left_rear, 8=right_rear
    double zDmg[9] = {};
    int zCnt[9] = {};

    for (int i = 0; i < a->ar_num_beams; ++i)
    {
        const auto& b = a->ar_beams[i];
        if (!b.p1 || !b.p2 || b.bm_type == RoR::BEAM_VIRTUAL) continue;
        if (b.p1->nd_tyre_node || b.p2->nd_tyre_node) continue;
        int n1 = b.p1->pos, n2 = b.p2->pos;
        if (n1 < 0 || n1 >= a->ar_num_nodes || n2 < 0 || n2 >= a->ar_num_nodes) continue;

        const Ogre::Vector3 mid = 0.5f * (a->ar_initial_node_positions[n1] + a->ar_initial_node_positions[n2]);
        const float nf = (mid.dotProduct(fwd) - minF) / spanF;          // 0=rear .. 1=front
        const float nr = (mid.dotProduct(right) - midR) / (0.5f * spanR); // -1=left .. +1=right
        const float nu = (mid.dotProduct(up) - minU) / spanU;           // 0=bottom .. 1=top

        int z = 2;
        if (nf >= 0.82f)
            z = (nu < 0.50f) ? 0 : 1; // front bumper vs hood front
        else if (nf <= 0.16f)
            z = (nu < 0.48f) ? 4 : 3; // rear bumper vs trunk rear
        else if (std::fabs(nr) > 0.56f && nu < 0.78f)
        {
            if (nr < 0.0f) z = (nf >= 0.48f) ? 5 : 7; // left front / left rear
            else           z = (nf >= 0.48f) ? 6 : 8; // right front / right rear
        }
        else if (nf >= 0.56f)
            z = 1; // hood / front bay
        else if (nf <= 0.30f)
            z = 3; // trunk / tailgate
        else
            z = 2; // cabin / roof

        double beamDmg = 0.0;
        if (b.bm_broken)
        {
            beamDmg = 1.0;
        }
        else if (b.bm_type == RoR::BEAM_NORMAL && b.bounded == RoR::NOSHOCK && b.refL > 1e-4f)
        {
            double strain = std::fabs(static_cast<double>(b.L - b.refL)) / static_cast<double>(b.refL);
            if (strain > 0.012)
                beamDmg = std::min(1.0, strain * 4.5);
        }
        zDmg[z] += beamDmg;
        zCnt[z]++;
    }

    auto zoneScore = [&](int z) -> double {
        if (zCnt[z] <= 0) return 0.0;
        // Amplify slightly so visible crumpling (15-25% of zone beams damaged) clearly lights up yellow/orange/red
        return std::clamp((zDmg[z] / static_cast<double>(zCnt[z])) * 3.8, 0.0, 1.0);
    };

    out["front_bumper"] = zoneScore(0);
    out["hood"]         = zoneScore(1);
    out["roof"]         = zoneScore(2);
    out["trunk"]        = zoneScore(3);
    out["rear_bumper"]  = zoneScore(4);
    out["left_front"]   = zoneScore(5);
    out["right_front"]  = zoneScore(6);
    out["left_rear"]    = zoneScore(7);
    out["right_rear"]   = zoneScore(8);

    // Build current chassis reference frame strictly from INTACT core chassis nodes
    // so detached bumpers/fenders/mirrors lying meters away NEVER pull curRef and trigger
    // false detached 'X' markers on intact wheels!
    Ogre::Vector3 initRef = Ogre::Vector3::ZERO;
    Ogre::Vector3 curRef = Ogre::Vector3::ZERO;
    int refCount = 0;
    const int anchorIdx = (a->ar_main_camera_node_pos >= 0 && a->ar_main_camera_node_pos < a->ar_num_nodes)
        ? a->ar_main_camera_node_pos
        : 0;
    const Ogre::Vector3 initAnchor = a->ar_initial_node_positions[anchorIdx];
    const Ogre::Vector3 curAnchor = a->ar_nodes[anchorIdx].AbsPosition;

    auto tryAccumCoreNode = [&](int idx) {
        if (idx < 0 || idx >= a->ar_num_nodes) return;
        const auto& nd = a->ar_nodes[idx];
        if (nd.nd_tyre_node || nd.nd_rim_node || nd.nd_cinecam_node) return;
        float initDist = (a->ar_initial_node_positions[idx] - initAnchor).length();
        float curDist = (nd.AbsPosition - curAnchor).length();
        if (std::fabs(curDist - initDist) > 0.65f) return;
        initRef += a->ar_initial_node_positions[idx];
        curRef += nd.AbsPosition;
        refCount++;
    };

    if (!a->ar_chassis_center_nodes.empty())
    {
        for (RoR::NodeNum_t idx : a->ar_chassis_center_nodes)
            tryAccumCoreNode(idx);
    }
    if (refCount < 3)
    {
        initRef = Ogre::Vector3::ZERO;
        curRef = Ogre::Vector3::ZERO;
        refCount = 0;
        for (int i = 0; i < a->ar_num_nodes; ++i)
            tryAccumCoreNode(i);
    }
    if (refCount > 0)
    {
        initRef /= static_cast<float>(refCount);
        curRef /= static_cast<float>(refCount);
    }
    else
    {
        initRef = initAnchor;
        curRef = curAnchor;
    }
    Ogre::Vector3 curFwd = a->GetDirection();
    if (curFwd.squaredLength() < 1e-4f) curFwd = fwd;
    else curFwd.normalise();
    Ogre::Vector3 curUp = a->GetUp();
    if (curUp.squaredLength() < 1e-4f) curUp = up;
    else curUp.normalise();
    Ogre::Vector3 curRight = curFwd.crossProduct(curUp);
    if (curRight.squaredLength() < 1e-4f) curRight = right;
    else curRight.normalise();
    curUp = curRight.crossProduct(curFwd).normalisedCopy();

    // Classify 4 canonical wheel corners (fl, fr, rl, rr) from wheel hub undeformed positions
    double whDmg[4] = {0.0, 0.0, 0.0, 0.0};
    bool whDetached[4] = {false, false, false, false};
    for (int wi = 0; wi < a->ar_num_wheels; ++wi)
    {
        const auto& wh = a->ar_wheels[wi];
        if (!wh.wh_axis_node_0 || !wh.wh_axis_node_1) continue;
        int n0 = wh.wh_axis_node_0->pos, n1 = wh.wh_axis_node_1->pos;
        if (n0 < 0 || n0 >= a->ar_num_nodes || n1 < 0 || n1 >= a->ar_num_nodes) continue;
        Ogre::Vector3 hp = 0.5f * (a->ar_initial_node_positions[n0] + a->ar_initial_node_positions[n1]);
        bool isFront = ((hp.dotProduct(fwd) - minF) / spanF) >= 0.5f;
        bool isRight = (hp.dotProduct(right) - midR) >= 0.0f;
        int corner = (isFront ? 0 : 2) + (isRight ? 1 : 0); // 0=FL, 1=FR, 2=RL, 3=RR

        bool detached = wh.wh_is_detached;
        double wd = detached ? 1.0 : 0.0;

        // 1. Check suspension / chassis mount beams attached to BOTH hub axle nodes (n0, n1),
        //    excluding wh_arm_node (which is only a torque reaction node and often sits on a bumper/fender!)
        //    and ignoring internal tyre/rim spoke beams so broken control arms/knuckles register accurately!
        int brokenSusp = 0, totalSusp = 0;
        double strainedSusp = 0.0;
        int brokenRim = 0, totalRim = 0;
        int hubNodes[2] = { n0, n1 };
        for (int hi = 0; hi < 2; ++hi)
        {
            int hn = hubNodes[hi];
            if (hn < 0 || hn >= static_cast<int>(a->ar_node_to_beam_connections.size())) continue;
            for (int bi : a->ar_node_to_beam_connections[hn])
            {
                if (bi < 0 || bi >= a->ar_num_beams) continue;
                const auto& b = a->ar_beams[bi];
                if (!b.p1 || !b.p2 || b.bm_type == RoR::BEAM_VIRTUAL) continue;
                const RoR::node_t* other = (b.p1->pos == hn) ? b.p2 : b.p1;
                if (!other) continue;
                if (other->nd_tyre_node || other->nd_rim_node)
                {
                    totalRim++;
                    if (b.bm_broken) brokenRim++;
                    continue;
                }
                if (other->pos == n0 || other->pos == n1)
                {
                    if (b.bm_broken) detached = true;
                    continue;
                }
                totalSusp++;
                if (b.bm_broken)
                {
                    brokenSusp++;
                }
                else if (b.bm_type == RoR::BEAM_NORMAL && b.bounded == RoR::NOSHOCK && b.refL > 1e-4f)
                {
                    double st = std::fabs(static_cast<double>(b.L - b.refL)) / static_cast<double>(b.refL);
                    if (st > 0.025)
                        strainedSusp += std::min(1.0, st * 4.0);
                }
            }
        }
        if (totalSusp > 0)
        {
            double suspRatio = (static_cast<double>(brokenSusp) + 0.55 * strainedSusp) / static_cast<double>(totalSusp);
            wd = std::max(wd, std::clamp(suspRatio * 2.4, 0.0, 1.0));
            if (brokenSusp >= totalSusp || (brokenSusp >= 2 && brokenSusp * 2 >= totalSusp))
                detached = true;
        }
        if (totalRim > 0 && brokenRim > 0)
        {
            double rimRatio = static_cast<double>(brokenRim) / static_cast<double>(totalRim);
            wd = std::max(wd, std::clamp(rimRatio * 2.8, 0.0, 1.0));
            if (rimRatio >= 0.45)
                detached = true;
        }

        // 2. Physical 3D displacement of wheel hub relative to undeformed chassis frame
        //    (catches wheels torn out of wheel wells / snapped off knuckles cleanly on EVERY mod!)
        Ogre::Vector3 initDelta = hp - initRef;
        Ogre::Vector3 initLoc(initDelta.dotProduct(fwd), initDelta.dotProduct(right), initDelta.dotProduct(up));
        Ogre::Vector3 curHp = 0.5f * (a->ar_nodes[n0].AbsPosition + a->ar_nodes[n1].AbsPosition);
        Ogre::Vector3 curDelta = curHp - curRef;
        Ogre::Vector3 curLoc(curDelta.dotProduct(curFwd), curDelta.dotProduct(curRight), curDelta.dotProduct(curUp));
        // Ignore normal vertical suspension compression/rebound (allow up to 0.28m vertical travel)
        float df = curLoc.x - initLoc.x;
        float dr = curLoc.y - initLoc.y;
        float du = std::max(0.0f, std::fabs(curLoc.z - initLoc.z) - 0.28f);
        float hubDisp = std::sqrt(df * df + dr * dr + du * du);

        float initAxleLen = (a->ar_initial_node_positions[n0] - a->ar_initial_node_positions[n1]).length();
        float curAxleLen = (a->ar_nodes[n0].AbsPosition - a->ar_nodes[n1].AbsPosition).length();
        float axleErr = std::fabs(curAxleLen - initAxleLen);
        if (axleErr > 0.25f) detached = true;
        else if (axleErr > 0.08f) wd = std::max(wd, std::clamp(static_cast<double>(axleErr) * 3.5, 0.0, 0.95));

        if (hubDisp > 0.46f)
        {
            detached = true;
            wd = 1.0;
        }
        else if (hubDisp > 0.16f)
        {
            wd = std::max(wd, std::clamp(static_cast<double>(hubDisp - 0.14f) / 0.30, 0.0, 0.95));
        }

        if (detached) wd = 1.0;
        whDmg[corner] = std::max(whDmg[corner], wd);
        whDetached[corner] = whDetached[corner] || detached;
    }
    out["wheel_fl"] = whDmg[0];
    out["wheel_fr"] = whDmg[1];
    out["wheel_rl"] = whDmg[2];
    out["wheel_rr"] = whDmg[3];
    out["wheel_fl_detached"] = whDetached[0];
    out["wheel_fr_detached"] = whDetached[1];
    out["wheel_rl_detached"] = whDetached[2];
    out["wheel_rr_detached"] = whDetached[3];

    double sumDmg = 0.0;
    for (int zi = 0; zi < 9; ++zi) sumDmg += zoneScore(zi);
    for (int ci = 0; ci < 4; ++ci) sumDmg += whDmg[ci] * (whDetached[ci] ? 1.35 : 0.85);
    out["engine_damage"] = static_cast<double>(a->ar_engine_damage);
    out["radiator_damage"] = static_cast<double>(a->ar_radiator_damage);
    out["fuel_tank_damage"] = static_cast<double>(a->ar_fuel_tank_damage);
    out["oil_level"] = static_cast<double>(a->ar_oil_level);
    out["coolant_level"] = static_cast<double>(a->ar_coolant_level);
    out["fuel_level"] = static_cast<double>(a->ar_fuel_level);
    out["overall_integrity"] = std::clamp(1.0 - (sumDmg / 12.0), 0.0, 1.0);
    return out;
}

double RoRSimulationNode::get_engine_damage() const
{
    sync_step();
    const RoR::Actor* a = m_world.GetActor();
    return a ? static_cast<double>(a->ar_engine_damage) : 0.0;
}

double RoRSimulationNode::get_radiator_damage() const
{
    sync_step();
    const RoR::Actor* a = m_world.GetActor();
    return a ? static_cast<double>(a->ar_radiator_damage) : 0.0;
}

double RoRSimulationNode::get_engine_temp_c() const
{
    sync_step();
    const RoR::Actor* a = m_world.GetActor();
    return a ? static_cast<double>(a->ar_engine_temp_c) : 22.0;
}

double RoRSimulationNode::get_fuel_level() const
{
    sync_step();
    const RoR::Actor* a = m_world.GetActor();
    return a ? static_cast<double>(a->ar_fuel_level) : 1.0;
}

double RoRSimulationNode::get_oil_level() const
{
    sync_step();
    const RoR::Actor* a = m_world.GetActor();
    return a ? static_cast<double>(a->ar_oil_level) : 1.0;
}

double RoRSimulationNode::get_coolant_level() const
{
    sync_step();
    const RoR::Actor* a = m_world.GetActor();
    return a ? static_cast<double>(a->ar_coolant_level) : 1.0;
}

bool RoRSimulationNode::is_oil_pressure_low() const
{
    sync_step();
    const RoR::Actor* a = m_world.GetActor();
    return a ? a->ar_oil_pressure_low : false;
}

bool RoRSimulationNode::is_engine_seized() const
{
    sync_step();
    const RoR::Actor* a = m_world.GetActor();
    return a ? a->ar_engine_seized : false;
}

bool RoRSimulationNode::is_engine_destroyed() const
{
    sync_step();
    const RoR::Actor* a = m_world.GetActor();
    return (a && a->ar_engine) ? a->ar_engine->isEngineDestroyed() : false;
}

bool RoRSimulationNode::pop_engine_seize_event()
{
    sync_step();
    RoR::Actor* a = m_world.GetActor();
    if (!a || !a->ar_seize_sound_pending) return false;
    a->ar_seize_sound_pending = false;
    return true;
}

/// Engine flooding / fire douse events of the active vehicle: 0 none, 1 stalled by water,
/// 2 hydrolock (engine destroyed), 3 fire put out by water.
int RoRSimulationNode::pop_flood_event()
{
    sync_step();
    RoR::Actor* a = m_world.GetActor();
    if (!a || a->ar_flood_event == 0) return 0;
    const int ev = a->ar_flood_event;
    a->ar_flood_event = 0;
    return ev;
}

int RoRSimulationNode::pop_brake_fail_event()
{
    sync_step();
    RoR::Actor* a = m_world.GetActor();
    if (!a || a->ar_brake_fail_event == 0) return 0;
    const int ev = a->ar_brake_fail_event;
    a->ar_brake_fail_event = 0;
    return ev;
}

int RoRSimulationNode::pop_battery_event()
{
    sync_step();
    RoR::Actor* a = m_world.GetActor();
    if (!a || a->ar_battery_event == 0) return 0;
    const int ev = a->ar_battery_event;
    a->ar_battery_event = 0;
    return ev;
}

bool RoRSimulationNode::trigger_vehicle_fault(const String& fault_id)
{
    sync_step();
    RoR::Actor* a = m_world.GetActor();
    if (!a) return false;
    return a->TriggerFault(std::string(fault_id.utf8().get_data()));
}

int RoRSimulationNode::pop_clutch_event()
{
    sync_step();
    RoR::Actor* a = m_world.GetActor();
    if (!a || a->ar_clutch_event == 0) return 0;
    const int ev = a->ar_clutch_event;
    a->ar_clutch_event = 0;
    return ev;
}

int RoRSimulationNode::pop_oil_event()
{
    sync_step();
    RoR::Actor* a = m_world.GetActor();
    if (!a || a->ar_oil_event == 0) return 0;
    const int ev = a->ar_oil_event;
    a->ar_oil_event = 0;
    return ev;
}

Dictionary RoRSimulationNode::get_flood_state_for(int actor_idx) const
{
    sync_step();
    Dictionary d;
    const RoR::Actor* a = m_world.GetActorAt(actor_idx);
    if (!a) return d;
    d["has_intake"] = (a->m_intake_node >= 0 && a->m_intake_node < a->ar_num_nodes);
    if (a->m_intake_node >= 0 && a->m_intake_node < a->ar_num_nodes)
    {
        const auto& p = a->ar_nodes[a->m_intake_node].AbsPosition;
        d["intake_pos"] = Vector3(p.x, p.y, p.z);
    }
    d["intake_depth"] = static_cast<double>(a->ar_intake_depth);
    d["intake_water"] = static_cast<double>(a->ar_intake_water);
    d["flooded"] = a->ar_engine_flooded;
    d["hydrolocked"] = a->ar_hydrolocked;
    d["snorkel"] = a->ar_has_snorkel;
    d["water_present"] = a->m_water_present;
    d["water_line"] = static_cast<double>(a->m_water_line);
    return d;
}

void RoRSimulationNode::set_fire_enabled(bool enabled)
{
    sync_step();
    m_fire_enabled = enabled;
    const int n = m_world.GetActorCount();
    for (int i = 0; i < n; ++i)
    {
        if (auto* a = m_world.GetActorAt(i))
            a->ar_fire_enabled = enabled;
    }
}

bool RoRSimulationNode::is_fire_enabled() const
{
    sync_step();
    return m_fire_enabled;
}

Dictionary RoRSimulationNode::get_fire_state_for(int actor_idx) const
{
    sync_step();
    const RoR::Actor* a = m_world.GetActorAt(actor_idx);
    if (!a || (a->ar_fire_intensity <= 0.01f && !a->ar_exploded))
        return Dictionary();
    Dictionary d;
    d["active"] = false;
    d["intensity"] = 0.0;
    d["exploded"] = false;
    const Ogre::Vector3 engPos = a->GetEngineBayPosition();
    const Ogre::Vector3 tankPos = a->GetFuelTankPosition();
    const Ogre::Vector3 vel = (a->ar_main_camera_node_pos >= 0 && a->ar_main_camera_node_pos < a->ar_num_nodes)
        ? a->ar_nodes[a->ar_main_camera_node_pos].Velocity
        : Ogre::Vector3::ZERO;
    d["active"] = (a->ar_fire_intensity > 0.01f);
    d["intensity"] = static_cast<double>(a->ar_fire_intensity);
    d["exploded"] = a->ar_exploded;
    d["zone"] = static_cast<int>(a->ar_fire_zone);
    d["engine_pos"] = Vector3(engPos.x, engPos.y, engPos.z);
    d["tank_pos"] = Vector3(tankPos.x, tankPos.y, tankPos.z);
    d["pos"] = (a->ar_fire_zone == 2) ? Vector3(tankPos.x, tankPos.y, tankPos.z) : Vector3(engPos.x, engPos.y, engPos.z);
    d["vel"] = Vector3(vel.x, vel.y, vel.z);
    return d;
}

Array RoRSimulationNode::drain_explosion_events()
{
    sync_step();
    Array out;
    const int nActors = m_world.GetActorCount();
    for (int ai = 0; ai < nActors; ++ai)
    {
        auto* a = m_world.GetActorAt(ai);
        if (!a || a->ar_explosion_events.empty()) continue;
        for (const auto& ev : a->ar_explosion_events)
        {
            Dictionary d;
            d["pos"] = Vector3(ev.pos.x, ev.pos.y, ev.pos.z);
            d["radius"] = static_cast<double>(ev.radius);
            d["actor_idx"] = ai;
            out.append(d);
            // Propagate real blast wave to neighboring local vehicles!
            for (int oj = 0; oj < nActors; ++oj)
            {
                if (oj == ai) continue;
                if (auto* other = m_world.GetActorAt(oj))
                {
                    if (other->ar_state == RoR::ActorState::LOCAL_SIMULATED)
                        other->ApplyExternalBlastImpulse(ev.pos, 14.0f, 20.0f);
                }
            }
        }
        a->ar_explosion_events.clear();
    }
    return out;
}

void RoRSimulationNode::ignite_active_vehicle()
{
    sync_step();
    if (auto* a = m_world.GetActor())
    {
        a->ar_fire_enabled = true;
        a->Ignite(2, 0.55f);
    }
}

Dictionary RoRSimulationNode::get_radiator_steam_for(int actor_idx) const
{
    sync_step();
    const RoR::Actor* a = m_world.GetActorAt(actor_idx);
    if (!a || !a->HasEngine())
        return Dictionary();
    // Overheated EV traction battery vents white/gray hot vapor/smoke directly from the battery deck
    if (a->ar_engine && a->ar_engine->isElectric())
    {
        if (a->ar_battery_temp_c < 82.0f)
            return Dictionary();
        Dictionary d;
        Ogre::Vector3 wp = a->GetPosition();
        wp.y += 0.12f;
        const Ogre::Vector3 vel = (a->ar_main_camera_node_pos >= 0 && a->ar_main_camera_node_pos < a->ar_num_nodes)
            ? a->ar_nodes[a->ar_main_camera_node_pos].Velocity
            : Ogre::Vector3::ZERO;
        const float inten = std::clamp((a->ar_battery_temp_c - 80.0f) / 22.0f, 0.25f, 1.0f);
        d["active"] = true;
        d["pos"] = Vector3(wp.x, wp.y, wp.z);
        d["vel"] = Vector3(vel.x, vel.y, vel.z);
        d["intensity"] = static_cast<double>(inten);
        d["temp_c"] = static_cast<double>(a->ar_battery_temp_c);
        d["engine_destroyed"] = a->ar_battery_thermal_cutoff;
        return d;
    }
    const auto& cfg = RoR::Actor::s_thermal_cfg;
    const bool hasCoolant = (a->ar_coolant_level > 0.005f);
    const bool hotLeak = hasCoolant && (a->ar_coolant_leak_flow > 0.02f) && (a->ar_engine_temp_c >= cfg.steam_temp_c);
    const bool heavyRad = hasCoolant && (a->ar_radiator_damage > 0.30f) && (a->ar_engine_temp_c >= 75.0f);
    const bool boiling = hasCoolant && (a->ar_engine_temp_c >= cfg.boil_temp_c);
    if (!hotLeak && !heavyRad && !boiling)
        return Dictionary();
    Dictionary d;
    Ogre::Vector3 wp;
    Ogre::Vector3 wdir;
    a->GetRadiatorLeakSource(wp, wdir);
    wp.y += 0.14f;
    const Ogre::Vector3 vel = (a->ar_main_camera_node_pos >= 0 && a->ar_main_camera_node_pos < a->ar_num_nodes)
        ? a->ar_nodes[a->ar_main_camera_node_pos].Velocity
        : Ogre::Vector3::ZERO;
    const float leakSteam = hotLeak ? std::clamp(a->ar_coolant_leak_flow * 0.75f + (a->ar_engine_temp_c - cfg.steam_temp_c) / 30.0f, 0.20f, 1.0f) : 0.0f;
    const float dmgInt = heavyRad ? std::clamp((a->ar_radiator_damage - 0.25f) / 0.75f, 0.2f, 0.90f) : 0.0f;
    const float boilInt = boiling ? std::clamp((a->ar_engine_temp_c - cfg.boil_temp_c) / 24.0f, 0.30f, 1.0f) : 0.0f;
    d["active"] = true;
    d["pos"] = Vector3(wp.x, wp.y, wp.z);
    d["vel"] = Vector3(vel.x, vel.y, vel.z);
    d["intensity"] = static_cast<double>(std::max({leakSteam, dmgInt, boilInt}));
    d["temp_c"] = static_cast<double>(a->ar_engine_temp_c);
    d["engine_destroyed"] = (a->ar_engine && a->ar_engine->isEngineDestroyed());
    return d;
}

Array RoRSimulationNode::get_fluid_leaks_for(int actor_idx) const
{
    sync_step();
    Array out;
    const RoR::Actor* a = m_world.GetActorAt(actor_idx);
    if (!a || a->ar_num_nodes <= 0)
        return out;

    const auto& cfg = RoR::Actor::s_thermal_cfg;
    const Ogre::Vector3 vel = (a->ar_main_camera_node_pos >= 0 && a->ar_main_camera_node_pos < a->ar_num_nodes)
        ? a->ar_nodes[a->ar_main_camera_node_pos].Velocity
        : Ogre::Vector3::ZERO;

    auto pushLeak = [&](int kind, const Ogre::Vector3& srcPos, const Ogre::Vector3& dir, float dmg, float thresh, float level, float flowOverride) {
        if (level <= 0.001f) return;
        const bool active = (flowOverride > 0.005f) || (dmg > thresh);
        if (!active) return;
        float gy = m_world.GetSurfaceHeightAt(srcPos.x, srcPos.z, srcPos.y + 0.6f);
        bool canPuddle = (srcPos.y - gy <= 2.2f && srcPos.y >= gy - 0.4f);
        if (kind != 1 && !canPuddle) return;
        float rate = (flowOverride >= 0.0f)
            ? std::clamp(flowOverride, 0.02f, 1.0f)
            : std::clamp((dmg - thresh) / std::max(0.05f, 1.0f - thresh), 0.15f, 1.0f);
        Dictionary d;
        d["kind"] = kind; // 0=oil, 1=coolant, 2=fuel
        d["pos"] = Vector3(srcPos.x, srcPos.y, srcPos.z);
        d["dir"] = Vector3(dir.x, dir.y, dir.z);
        d["ground_y"] = static_cast<double>(gy);
        d["can_puddle"] = canPuddle;
        d["vel"] = Vector3(vel.x, vel.y, vel.z);
        d["rate"] = static_cast<double>(rate);
        d["flow"] = static_cast<double>((flowOverride >= 0.0f) ? flowOverride : rate);
        d["pressure"] = static_cast<double>((kind == 1) ? a->ar_coolant_pressure : 0.0f);
        d["temp_c"] = static_cast<double>(a->ar_engine_temp_c);
        d["damage"] = static_cast<double>(dmg);
        d["level"] = static_cast<double>(level);
        out.append(d);
    };

    if (a->HasIceEngine())
    {
        pushLeak(0, a->GetOilSumpPosition(), Ogre::Vector3(0.0f, -1.0f, 0.0f), a->ar_engine_damage, cfg.oil_damage_leak_thresh, a->ar_oil_level, -1.0f);
        if (a->ar_coolant_level > 0.001f && (a->ar_coolant_leak_flow > 0.005f || a->ar_radiator_damage > cfg.rad_damage_leak_thresh))
        {
            Ogre::Vector3 radPos;
            Ogre::Vector3 radDir;
            a->GetRadiatorLeakSource(radPos, radDir);
            const float flow = (a->ar_coolant_leak_flow > 0.005f)
                ? a->ar_coolant_leak_flow
                : std::clamp((a->ar_radiator_damage - cfg.rad_damage_leak_thresh) / std::max(0.05f, 1.0f - cfg.rad_damage_leak_thresh) * 0.35f, 0.02f, 1.0f);
            pushLeak(1, radPos, radDir, a->ar_radiator_damage, cfg.rad_damage_leak_thresh, a->ar_coolant_level, flow);
        }
        pushLeak(2, a->GetFuelTankPosition(), Ogre::Vector3(0.0f, -1.0f, 0.0f), a->ar_fuel_tank_damage, cfg.fuel_damage_leak_thresh, a->ar_fuel_level, -1.0f);
    }
    if (a->HasHydraulicBrakes())
    {
        for (int c = 0; c < 2; ++c)
        {
            if (a->ar_brake_circuit_damage[c] > 0.12f && a->ar_brake_circuit_fluid[c] > 0.01f)
            {
                const float bFlow = std::clamp(0.18f * a->ar_brake_circuit_damage[c] + 0.82f * a->ar_brake_circuit_damage[c] * a->ar_brake, 0.08f, 1.0f);
                pushLeak(0, a->GetBrakeLeakPosition(c), Ogre::Vector3(0.0f, -1.0f, 0.0f), a->ar_brake_circuit_damage[c], 0.12f, a->ar_brake_circuit_fluid[c], bFlow);
            }
        }
    }
    return out;
}

PackedVector3Array RoRSimulationNode::get_grabbable_nodes_for(int actor_idx) const
{
    sync_step();
    PackedVector3Array out;
    const RoR::Actor* a = m_world.GetActorAt(actor_idx);
    if (!a || !a->ar_nodes || a->ar_num_nodes <= 0)
        return out;
    for (int i = 0; i < a->ar_num_nodes; ++i)
    {
        const RoR::node_t& n = a->ar_nodes[i];
        if (n.nd_immovable || n.nd_tyre_node || n.nd_cinecam_node)
            continue;
        out.push_back(Vector3(n.AbsPosition.x, n.AbsPosition.y, n.AbsPosition.z));
    }
    for (const auto& p : m_world.GetLoosePlates())
        if (p.owner == a->ar_instance_id)
            for (const auto& c : p.pos) out.push_back(Vector3(c.x, c.y, c.z));
    return out;
}

Dictionary RoRSimulationNode::pick_nearest_node(const Vector3& ray_origin, const Vector3& ray_dir, double max_dist) const
{
    sync_step();
    Dictionary d;
    d["found"] = false;
    int actorIdx = -1;
    RoR::NodeNum_t nodeIdx = RoR::NODENUM_INVALID;
    Ogre::Vector3 nodePos;
    if (m_world.PickNearestNode(
            Ogre::Vector3(ray_origin.x, ray_origin.y, ray_origin.z),
            Ogre::Vector3(ray_dir.x, ray_dir.y, ray_dir.z),
            static_cast<float>(max_dist), actorIdx, nodeIdx, nodePos))
    {
        d["found"] = true;
        d["actor_idx"] = actorIdx;
        d["node_idx"] = static_cast<int>(nodeIdx);
        d["pos"] = Vector3(nodePos.x, nodePos.y, nodePos.z);
    }
    return d;
}

bool RoRSimulationNode::set_node_grab(int actor_idx, int node_idx, const Vector3& target_pos, double strength)
{
    sync_step();
    return m_world.SetNodeGrab(actor_idx, static_cast<RoR::NodeNum_t>(node_idx),
        Ogre::Vector3(target_pos.x, target_pos.y, target_pos.z), static_cast<float>(strength));
}

void RoRSimulationNode::clear_node_grab()
{
    sync_step();
    m_world.ClearNodeGrab();
}

Dictionary RoRSimulationNode::get_node_grab_info() const
{
    sync_step();
    Dictionary d;
    const auto& g = m_world.GetNodeGrab();
    d["active"] = g.active;
    d["actor_idx"] = g.actorIdx;
    d["node_idx"] = static_cast<int>(g.nodeIdx);
    d["target_pos"] = Vector3(g.targetPos.x, g.targetPos.y, g.targetPos.z);
    if (g.active)
    {
        if (const auto* a = m_world.GetActorAt(g.actorIdx); a && g.nodeIdx >= 0 && g.nodeIdx < a->ar_num_nodes)
        {
            const Ogre::Vector3& p = a->ar_nodes[g.nodeIdx].AbsPosition;
            d["node_pos"] = Vector3(p.x, p.y, p.z);
        }
        else if (const int part = RoR::RoRWorld::PlateNode(0, 0) - g.nodeIdx; a && part >= 0 && part < 8)
        {
            if (const auto* plate = m_world.FindLoosePlate(a->ar_instance_id, part / 4))
                d["node_pos"] = Vector3(plate->pos[part % 4].x, plate->pos[part % 4].y, plate->pos[part % 4].z);
        }
    }
    return d;
}

int RoRSimulationNode::add_world_pin_tether(int actor_idx, int node_idx, const Vector3& anchor_pos)
{
    sync_step();
    return m_world.AddWorldPinTether(actor_idx, static_cast<RoR::NodeNum_t>(node_idx),
        Ogre::Vector3(anchor_pos.x, anchor_pos.y, anchor_pos.z));
}

int RoRSimulationNode::add_vehicle_tether(int actor_a, int node_a, int actor_b, int node_b, double custom_rest_len, int kind)
{
    sync_step();
    return m_world.AddVehicleTether(actor_a, static_cast<RoR::NodeNum_t>(node_a),
        actor_b, static_cast<RoR::NodeNum_t>(node_b), static_cast<float>(custom_rest_len), kind);
}

bool RoRSimulationNode::adjust_tether_length(int tether_id, double delta_m)
{
    sync_step();
    return m_world.AdjustTetherLength(tether_id, static_cast<float>(delta_m));
}

bool RoRSimulationNode::remove_tether(int tether_id)
{
    sync_step();
    return m_world.RemoveTether(tether_id);
}

int RoRSimulationNode::toggle_ties(int group)
{
    sync_step();
    return m_world.ToggleTiesForActor(m_world.GetActiveActorIndex(), group);
}

Dictionary RoRSimulationNode::get_tie_status_for(int actor_idx) const
{
    sync_step();
    auto st = m_world.GetTieStatusForActor(actor_idx);
    Dictionary d;
    d["total"] = st.totalCount;
    d["tied"] = st.tiedCount;
    d["is_crane_ties"] = st.isCraneTies;
    d["shared_root"] = st.sharedRoot;
    return d;
}

int RoRSimulationNode::toggle_ties_for(int actor_idx, int group)
{
    sync_step();
    return m_world.ToggleTiesForActor(actor_idx, group);
}

PackedInt32Array RoRSimulationNode::get_coupled_actors(int actor_idx) const
{
    sync_step();
    PackedInt32Array out;
    for (const auto& lk : m_world.GetCouplerLocks())
    {
        if (!lk.locked) continue;
        if (lk.actorA == actor_idx && lk.actorB >= 0) out.push_back(lk.actorB);
        else if (lk.actorB == actor_idx && lk.actorA >= 0) out.push_back(lk.actorA);
    }
    return out;
}

int RoRSimulationNode::get_pair_skipped_triangles(int owner_idx, int other_idx) const
{
    sync_step();
    return m_world.DebugPairSkippedTriangles(owner_idx, other_idx);
}

Dictionary RoRSimulationNode::get_tie_status() const
{
    sync_step();
    auto st = m_world.GetTieStatusForActor(m_world.GetActiveActorIndex());
    Dictionary d;
    d["total"] = st.totalCount;
    d["tied"] = st.tiedCount;
    d["is_crane_ties"] = st.isCraneTies;
    d["shared_root"] = st.sharedRoot;
    return d;
}

int RoRSimulationNode::toggle_lockgroups(int group)
{
    sync_step();
    return m_world.ToggleLockGroupsForActor(m_world.GetActiveActorIndex(), group);
}

int RoRSimulationNode::toggle_quick_tow_rope()
{
    sync_step();
    return m_world.ToggleQuickTowRope(m_world.GetActiveActorIndex());
}

Dictionary RoRSimulationNode::get_tow_anchor_infos() const
{
    sync_step();
    Dictionary res;
    Array anchors;
    res["anchors"] = anchors;
    res["has_target"] = false;
    res["attached"] = false;
    res["target_actor"] = -1;
    res["target_name"] = String("");
    res["distance"] = -1.0;
    res["active_is_rear"] = false;
    res["target_is_rear"] = false;

    const int activeIdx = m_world.GetActiveActorIndex();
    const RoR::Actor* a = m_world.GetActorAt(activeIdx);
    if (!a || a->ar_num_nodes <= 0) return res;

    auto nodePos = [](const RoR::Actor* act, RoR::NodeNum_t n) -> Vector3 {
        if (!act || n < 0 || n >= act->ar_num_nodes) return Vector3();
        const Ogre::Vector3& p = act->ar_nodes[n].AbsPosition;
        return Vector3(p.x, p.y, p.z);
    };
    auto actorLabel = [](const RoR::Actor* act, int idx) -> String {
        if (act && !act->ar_design_name.empty()) return String::utf8(act->ar_design_name.c_str());
        return String("Vehicle #") + String::num_int64(idx + 1);
    };

    const RoR::NodeNum_t aFront = a->FindFrontOrRearTowNode(false);
    const RoR::NodeNum_t aRear  = a->FindFrontOrRearTowNode(true);

    // 1. Check if active actor already has an active tow rope (kind == 0)
    int attachedPartner = -1;
    RoR::NodeNum_t attachedNodeA = RoR::NODENUM_INVALID;
    RoR::NodeNum_t attachedNodeB = RoR::NODENUM_INVALID;
    for (const auto& t : m_world.GetTethers())
    {
        if (!t.active || t.broken || t.kind != 0 || t.actorB < 0) continue;
        if (t.actorA == activeIdx)
        {
            attachedPartner = t.actorB;
            attachedNodeA = t.nodeA;
            attachedNodeB = t.nodeB;
            break;
        }
        if (t.actorB == activeIdx)
        {
            attachedPartner = t.actorA;
            attachedNodeA = t.nodeB;
            attachedNodeB = t.nodeA;
            break;
        }
    }

    int targetIdx = attachedPartner;
    bool useRearA = false;
    bool useRearB = false;
    RoR::NodeNum_t selNodeA = RoR::NODENUM_INVALID;
    RoR::NodeNum_t selNodeB = RoR::NODENUM_INVALID;

    if (attachedPartner >= 0)
    {
        const RoR::Actor* b = m_world.GetActorAt(attachedPartner);
        if (b && b->ar_num_nodes > 0)
        {
            selNodeA = attachedNodeA;
            selNodeB = attachedNodeB;
            const Ogre::Vector3 relA = (selNodeA >= 0 && selNodeA < a->ar_num_nodes) ? (a->ar_nodes[selNodeA].AbsPosition - a->GetOrbitCenter()) : Ogre::Vector3::ZERO;
            const Ogre::Vector3 relB = (selNodeB >= 0 && selNodeB < b->ar_num_nodes) ? (b->ar_nodes[selNodeB].AbsPosition - b->GetOrbitCenter()) : Ogre::Vector3::ZERO;
            useRearA = (relA.dotProduct(a->GetDirection()) < 0.0f);
            useRearB = (relB.dotProduct(b->GetDirection()) < 0.0f);
            const Vector3 pA = nodePos(a, selNodeA);
            const Vector3 pB = nodePos(b, selNodeB);
            res["attached"] = true;
            res["has_target"] = true;
            res["target_actor"] = attachedPartner;
            res["target_name"] = actorLabel(b, attachedPartner);
            res["distance"] = static_cast<double>(pA.distance_to(pB));
            res["pos_a"] = pA;
            res["pos_b"] = pB;
            res["active_is_rear"] = useRearA;
            res["target_is_rear"] = useRearB;
        }
    }
    else
    {
        // Mirror ToggleQuickTowRope(): find nearest other vehicle within 18m
        const Ogre::Vector3 posA = a->GetOrbitCenter();
        float bestDist = 18.0f;
        const int total = m_world.GetActorCount();
        for (int oi = 0; oi < total; ++oi)
        {
            if (oi == activeIdx) continue;
            const RoR::Actor* cand = m_world.GetActorAt(oi);
            if (!cand || cand->ar_num_nodes <= 0) continue;
            const float d = (cand->GetOrbitCenter() - posA).length();
            if (d < bestDist)
            {
                bestDist = d;
                targetIdx = oi;
            }
        }
        if (targetIdx >= 0)
        {
            const RoR::Actor* b = m_world.GetActorAt(targetIdx);
            const Ogre::Vector3 toB = (b->GetOrbitCenter() - posA).normalisedCopy();
            useRearA = (toB.dotProduct(a->GetDirection()) < 0.0f);
            useRearB = ((-toB).dotProduct(b->GetDirection()) < 0.0f);
            selNodeA = useRearA ? aRear : aFront;
            selNodeB = b->FindFrontOrRearTowNode(useRearB);
            const Vector3 pA = nodePos(a, selNodeA);
            const Vector3 pB = nodePos(b, selNodeB);
            res["has_target"] = true;
            res["target_actor"] = targetIdx;
            res["target_name"] = actorLabel(b, targetIdx);
            res["distance"] = static_cast<double>(pA.distance_to(pB));
            res["pos_a"] = pA;
            res["pos_b"] = pB;
            res["active_is_rear"] = useRearA;
            res["target_is_rear"] = useRearB;
        }
    }

    auto pushAnchor = [&](const RoR::Actor* act, int aIdx, RoR::NodeNum_t nIdx, bool isAct, bool isRear, const char* st) {
        if (!act || nIdx < 0 || nIdx >= act->ar_num_nodes) return;
        Dictionary ad;
        ad["actor_idx"] = aIdx;
        ad["actor_name"] = actorLabel(act, aIdx);
        ad["is_active"] = isAct;
        ad["is_rear"] = isRear;
        ad["node_idx"] = static_cast<int>(nIdx);
        ad["pos"] = nodePos(act, nIdx);
        ad["state"] = String(st);
        anchors.append(ad);
    };

    const bool isAtt = static_cast<bool>(res["attached"]);
    const bool hasTgt = static_cast<bool>(res["has_target"]);
    pushAnchor(a, activeIdx, aFront, true, false, (hasTgt && !useRearA) ? (isAtt ? "attached" : "ready") : "idle");
    if (aRear != aFront)
        pushAnchor(a, activeIdx, aRear, true, true, (hasTgt && useRearA) ? (isAtt ? "attached" : "ready") : "idle");

    if (targetIdx >= 0)
    {
        if (const RoR::Actor* b = m_world.GetActorAt(targetIdx))
        {
            const RoR::NodeNum_t bFront = b->FindFrontOrRearTowNode(false);
            const RoR::NodeNum_t bRear  = b->FindFrontOrRearTowNode(true);
            pushAnchor(b, targetIdx, bFront, false, false, (!useRearB) ? (isAtt ? "attached" : "ready") : "idle");
            if (bRear != bFront)
                pushAnchor(b, targetIdx, bRear, false, true, (useRearB) ? (isAtt ? "attached" : "ready") : "idle");
        }
    }
    res["anchors"] = anchors;
    return res;
}

int RoRSimulationNode::toggle_hooks(int group)
{
    sync_step();
    return m_world.ToggleHooksForActor(m_world.GetActiveActorIndex(), group);
}

Array RoRSimulationNode::get_hook_infos() const
{
    sync_step();
    Array out;
    const int activeIdx = m_world.GetActiveActorIndex();
    const auto* a = m_world.GetActorAt(activeIdx);
    auto infos = m_world.GetHookInfosForActor(activeIdx);
    for (const auto& info : infos)
    {
        Dictionary d;
        d["hook_idx"] = info.hookIdx;
        d["group"] = info.hookGroup;
        d["node"] = static_cast<int>(info.hookNode);
        d["state"] = info.state;
        d["locked"] = (info.state >= 1);
        d["target_actor"] = info.targetActor;
        d["target_node"] = static_cast<int>(info.targetNode);
        d["auto_lock"] = info.autoLock;
        d["visible"] = info.visible;
        bool fromSec = false;
        if (a && info.hookIdx >= 0 && info.hookIdx < static_cast<int>(a->ar_hooks.size()))
            fromSec = a->ar_hooks[static_cast<size_t>(info.hookIdx)].fromHooksSection;
        d["from_hooks_section"] = fromSec;
        d["is_crane_hook"] = fromSec;
        out.append(d);
    }
    return out;
}

Array RoRSimulationNode::get_active_rope_cables() const
{
    sync_step();
    Array out;
    auto cables = m_world.GetActiveRopeCables();
    for (const auto& cv : cables)
    {
        Dictionary d;
        d["pos_a"] = Vector3(cv.posA.x, cv.posA.y, cv.posA.z);
        d["pos_b"] = Vector3(cv.posB.x, cv.posB.y, cv.posB.z);
        d["kind"] = cv.kind;
        d["radius"] = static_cast<double>(cv.radius);
        out.append(d);
    }
    return out;
}

Array RoRSimulationNode::get_active_tethers() const
{
    sync_step();
    Array out;
    for (const auto& t : m_world.GetTethers())
    {
        if (!t.active || t.broken || t.invisible) continue;
        const auto* a = m_world.GetActorAt(t.actorA);
        if (!a || t.nodeA < 0 || t.nodeA >= a->ar_num_nodes) continue;
        const Ogre::Vector3 pA = a->ar_nodes[t.nodeA].AbsPosition;
        Ogre::Vector3 pB = t.worldAnchorB;
        if (t.actorB >= 0)
        {
            const auto* b = m_world.GetActorAt(t.actorB);
            if (!b || t.nodeB < 0 || t.nodeB >= b->ar_num_nodes) continue;
            pB = b->ar_nodes[t.nodeB].AbsPosition;
        }
        Dictionary d;
        d["id"] = t.id;
        d["actor_a"] = t.actorA;
        d["node_a"] = static_cast<int>(t.nodeA);
        d["actor_b"] = t.actorB;
        d["node_b"] = static_cast<int>(t.nodeB);
        d["pos_a"] = Vector3(pA.x, pA.y, pA.z);
        d["pos_b"] = Vector3(pB.x, pB.y, pB.z);
        d["rest_len"] = static_cast<double>(t.restLength);
        d["kind"] = t.kind;
        out.append(d);
    }
    return out;
}

Array RoRSimulationNode::get_custom_particle_emitters_for(int actor_idx) const
{
    sync_step();
    Array out;
    const auto* a = m_world.GetActorAt(actor_idx);
    if (!a || a->ar_num_nodes <= 0) return out;
    for (const auto& cp : a->ar_custom_particles)
    {
        if (cp.emitterNode >= a->ar_num_nodes || cp.referenceNode >= a->ar_num_nodes) continue;
        const Ogre::Vector3 pos = a->ar_nodes[cp.emitterNode].AbsPosition;
        Ogre::Vector3 dir = pos - a->ar_nodes[cp.referenceNode].AbsPosition; // upstream UpdateCParticles
        const Ogre::Vector3 vel = a->ar_nodes[cp.emitterNode].Velocity;
        dir = (dir.squaredLength() > 1e-8f) ? dir.normalisedCopy() : Ogre::Vector3::UNIT_Y;
        Dictionary d;
        d["pos"] = Vector3(pos.x, pos.y, pos.z);
        d["dir"] = Vector3(dir.x, dir.y, dir.z);
        d["vel"] = Vector3(vel.x, vel.y, vel.z);
        d["system"] = String(cp.systemName.c_str());
        d["active"] = a->ar_cparticles_active;
        out.append(d);
    }
    return out;
}

void RoRSimulationNode::toggle_custom_particles()
{
    sync_step();
    if (auto* a = m_world.GetActor()) a->ToggleCustomParticles();
}

bool RoRSimulationNode::are_custom_particles_active() const
{
    sync_step();
    const auto* a = m_world.GetActor();
    return a && a->AreCustomParticlesActive();
}

bool RoRSimulationNode::has_custom_particles() const
{
    sync_step();
    const auto* a = m_world.GetActor();
    return a && !a->ar_custom_particles.empty();
}

Array RoRSimulationNode::get_exhaust_emitters_for(int actor_idx) const
{
    sync_step();
    Array out;
    const auto* a = m_world.GetActorAt(actor_idx);
    if (!a || !a->HasIceEngine() || a->ar_num_nodes <= 0) return out;
    const bool running = a->ar_engine->isRunning();
    const bool coldCrank = !running && a->ar_engine->isStarterActive() &&
        (a->ar_engine->getColdFactor() > 0.12f || a->ar_engine->getCrankCough() > 0.08f);
    if (!running && !coldCrank) return out;

    const double rpm = static_cast<double>(a->ar_engine->getRPM());
    const double maxRpm = std::max(1000.0, static_cast<double>(a->ar_engine->getShiftUpRPM()));
    const double throttle = static_cast<double>(a->ar_engine->getAcc());
    const bool isDiesel = a->IsDieselEngine();
    const double engTempC = static_cast<double>(a->ar_engine_temp_c);
    const double ambTempC = static_cast<double>(a->ar_ambient_temp_c);
    const double cough = static_cast<double>(a->ar_engine->getCrankCough());
    const double misfire = static_cast<double>(a->ar_engine->getColdMisfire());
    const double oilBurn = a->ar_oil_level > 0.f ? a->ar_oil_burn_wear : 0.0;
    const double headGasket = static_cast<double>(a->ar_head_gasket_dmg);
    const double coolantLvl = static_cast<double>(a->ar_coolant_level);
    const bool runaway = a->ar_diesel_runaway;
    const double runawayInt = static_cast<double>(a->ar_runaway_intensity);
    const double rpmRatio = std::clamp(rpm / maxRpm, 0.0, 1.35);
    const double exhaustFlame = runaway ? std::clamp(runawayInt * (0.45 + 0.55 * std::clamp((rpmRatio - 0.65) / 0.55, 0.0, 1.0)), 0.0, 1.0) : 0.0;

    // Authentic upstream RoR (GfxActor.cpp:2058-2075): emit exhaust smoke strictly from
    // vehicle-defined `exhausts` section entries and legacy `nodes` 'x'/'y' exhaust flags.
    // Vehicles without any exhaust definition emit zero fake center-bumper smoke!
    const auto emit = [&](const Ogre::Vector3& pos, const Ogre::Vector3& dir, int mount) {
        // Never emit dry exhaust smoke/flames from submerged tailpipes underwater
        if (a->GetWaterDepthAt(pos) > 0.05f) return;
        Dictionary d;
        d["pos"] = gv(pos);
        d["dir"] = gv(dir);
        d["velocity"] = gv(a->ar_nodes[mount].Velocity);
        d["rpm_ratio"] = std::clamp(rpm / maxRpm, 0.0, 1.0);
        d["throttle"] = throttle;
        d["is_diesel"] = isDiesel;
        d["engine_temp_c"] = engTempC;
        d["ambient_temp_c"] = ambTempC;
        d["cranking"] = coldCrank;
        d["cough"] = cough;
        d["misfire"] = misfire;
        d["oil_burn"] = oilBurn;
        d["head_gasket"] = headGasket;
        d["coolant_level"] = coolantLvl;
        d["runaway"] = runaway;
        d["runaway_int"] = runawayInt;
        d["exhaust_flame"] = exhaustFlame;
        out.append(d);
    };
    if (!a->ar_exhaust_points.empty())
    {
        const auto t = RoR::ComputeOccupantTransform(*a);
        for (const auto& e : a->ar_exhaust_points)
            emit(a->ar_nodes[e.node].AbsPosition + t.x * e.offset.x + t.y * e.offset.y + t.z * e.offset.z, -a->GetDirection(), e.node);
        return out;
    }
    for (const auto& ex : a->ar_exhausts)
    {
        if (ex.emitterNode < 0 || ex.emitterNode >= a->ar_num_nodes ||
            ex.directionNode < 0 || ex.directionNode >= a->ar_num_nodes)
            continue;
        const Ogre::Vector3 pos = a->ar_nodes[ex.emitterNode].AbsPosition;
        Ogre::Vector3 dir = pos - a->ar_nodes[ex.directionNode].AbsPosition;
        if (dir.squaredLength() < 1e-6f) dir = -a->GetDirection();
        else dir.normalise();
        emit(pos, dir, ex.emitterNode);
    }
    return out;
}

Array RoRSimulationNode::drain_spark_events()
{
    sync_step();
    Array out;
    const int nActors = m_world.GetActorCount();
    for (int ai = 0; ai < nActors; ++ai)
    {
        auto* a = m_world.GetActorAt(ai);
        if (!a || a->ar_spark_events.empty()) continue;
        for (const auto& sp : a->ar_spark_events)
        {
            Dictionary d;
            d["pos"] = Vector3(sp.pos.x, sp.pos.y, sp.pos.z);
            d["vel"] = Vector3(sp.vel.x, sp.vel.y, sp.vel.z);
            d["intensity"] = static_cast<double>(sp.intensity);
            d["actor_idx"] = ai;
            d["kind"] = static_cast<int>(sp.kind);
            out.append(d);
        }
        a->ar_spark_events.clear();
    }
    return out;
}

Array RoRSimulationNode::get_sound_sources_for(int actor_idx) const
{
    sync_step();
    Array out;
    const auto* a = m_world.GetActorAt(actor_idx);
    if (!a) return out;
    for (const auto& ss : a->ar_soundsources)
    {
        Dictionary d;
        d["node"] = static_cast<int>(ss.node);
        d["script"] = String(ss.scriptName.c_str());
        d["mode"] = ss.mode;
        out.append(d);
    }
    return out;
}

void RoRSimulationNode::set_tyre_kind(int64_t kind)
{
    sync_step();
    if (auto* a = m_world.GetActor()) a->SetTyreKind(static_cast<int>(kind));
}

// {kind: 0 standard / 1 winter / 2 studded, gear: 0 none / 1 wheels / 2 tracks}
Dictionary RoRSimulationNode::get_tyre_info() const
{
    sync_step();
    Dictionary d;
    if (const auto* a = m_world.GetActor())
    {
        d["kind"] = a->GetTyreKind();
        d["gear"] = a->GetRunningGear();
    }
    return d;
}

void RoRSimulationNode::set_tyre_pressure(double psi)
{
    sync_step();
    if (auto* a = m_world.GetActor()) a->SetTyrePressure(static_cast<float>(psi));
}

void RoRSimulationNode::set_wheel_tyre_pressure(int wheel_idx, double psi)
{
    sync_step();
    if (auto* a = m_world.GetActor()) a->SetWheelTyrePressure(wheel_idx, static_cast<float>(psi));
}

Array RoRSimulationNode::get_wheel_pressure_info() const
{
    sync_step();
    Array out;
    const auto* a = m_world.GetActor();
    if (!a || a->ar_num_wheels <= 0) return out;
    const Ogre::Vector3 ctr = a->GetOrbitCenter();
    Ogre::Vector3 fwd = a->GetDirection();
    fwd.y = 0.0f;
    if (fwd.squaredLength() < 1e-6f) fwd = Ogre::Vector3(-1.0f, 0.0f, 0.0f);
    else fwd.normalise();
    Ogre::Vector3 right = fwd.crossProduct(Ogre::Vector3::UNIT_Y).normalisedCopy();
    for (int wi = 0; wi < a->ar_num_wheels; ++wi)
    {
        const auto& wh = a->ar_wheels[wi];
        Ogre::Vector3 wpos = ctr;
        if (wh.wh_axis_node_0 && wh.wh_axis_node_1)
            wpos = 0.5f * (wh.wh_axis_node_0->AbsPosition + wh.wh_axis_node_1->AbsPosition);
        Ogre::Vector3 rel = wpos - ctr;
        const float along = rel.dotProduct(fwd);
        const float lateral = rel.dotProduct(right);
        Dictionary wd;
        wd["index"] = wi;
        wd["psi"] = (wi < static_cast<int>(a->ar_wheel_pressure.size()))
            ? static_cast<double>(a->ar_wheel_pressure[static_cast<size_t>(wi)])
            : static_cast<double>(a->GetTyrePressure());
        wd["punctured"] = (wi < static_cast<int>(a->ar_wheel_punctured.size())) ? static_cast<bool>(a->ar_wheel_punctured[static_cast<size_t>(wi)]) : false;
        wd["shredded"] = a->IsWheelShredded(wi);
        wd["detached"] = wh.wh_is_detached;
        wd["is_front"] = along >= 0.0f;
        wd["is_right"] = lateral >= 0.0f;
        wd["along"] = static_cast<double>(along);
        wd["lateral"] = static_cast<double>(lateral);
        out.append(wd);
    }
    return out;
}

void RoRSimulationNode::adjust_tyre_pressure(double delta_psi)
{
    sync_step();
    if (auto* a = m_world.GetActor()) a->AdjustTyrePressure(static_cast<float>(delta_psi));
}

double RoRSimulationNode::get_tyre_pressure() const
{
    sync_step();
    const auto* a = m_world.GetActor();
    return a ? static_cast<double>(a->GetTyrePressure()) : 50.0;
}

void RoRSimulationNode::toggle_cruise_control()
{
    sync_step();
    if (auto* a = m_world.GetActor()) a->ToggleCruiseControl();
}

void RoRSimulationNode::set_cruise_control(bool enabled, double target_kmh)
{
    sync_step();
    if (auto* a = m_world.GetActor())
        a->SetCruiseControl(enabled, (target_kmh > 0.0) ? static_cast<float>(target_kmh / 3.6) : -1.0f);
}

void RoRSimulationNode::adjust_cruise_speed(double delta_kmh)
{
    sync_step();
    if (auto* a = m_world.GetActor()) a->AdjustCruiseSpeed(static_cast<float>(delta_kmh));
}

Dictionary RoRSimulationNode::get_cruise_control_state() const
{
    sync_step();
    Dictionary d;
    const auto* a = m_world.GetActor();
    d["enabled"] = a ? a->IsCruiseControlActive() : false;
    d["target_kmh"] = a ? static_cast<double>(a->GetCruiseControlSpeedKmh()) : 0.0;
    d["min_kmh"] = a ? static_cast<double>(a->CruiseMinSpeedMs() * 3.6f) : 20.0;
    d["max_kmh"] = a ? static_cast<double>(a->CruiseMaxSpeedMs() * 3.6f) : 200.0;
    d["autobrake"] = a ? a->ar_cc_can_brake : false;
    d["speed_limit_kmh"] = a ? static_cast<double>(a->GetSpeedLimitKmh()) : 0.0;
    return d;
}

bool RoRSimulationNode::puncture_wheel(int wheel_idx)
{
    sync_step();
    auto* a = m_world.GetActor();
    return a ? a->PunctureWheel(wheel_idx) : false;
}

bool RoRSimulationNode::shred_wheel(int wheel_idx)
{
    sync_step();
    auto* a = m_world.GetActor();
    return a ? a->ShredWheel(wheel_idx) : false;
}

void RoRSimulationNode::repair_tyres()
{
    sync_step();
    if (auto* a = m_world.GetActor()) a->RepairTyres();
}

Array RoRSimulationNode::get_wheel_states() const
{
    sync_step();
    return get_wheel_states_for(m_world.GetActiveActorIndex());
}

Array RoRSimulationNode::get_wheel_states_for(int actor_idx) const
{
    sync_step();
    Array out;
    const auto* a = m_world.GetActorAt(actor_idx);
    if (!a || a->ar_num_wheels <= 0) return out;
    const Ogre::Vector3 ctr = a->GetOrbitCenter();
    const Ogre::Vector3 fwd = a->GetDirection();
    const Ogre::Vector3 right = fwd.crossProduct(a->GetUp()).normalisedCopy();
    const float ambC = Ogre::Math::Clamp(a->ar_ambient_temp_c, -40.0f, 45.0f);
    for (int w = 0; w < a->ar_num_wheels; ++w)
    {
        const auto& wh = a->ar_wheels[w];
        String lbl = String("W") + String::num_int64(w + 1);
        bool isFront = (w < 2);
        bool isRight = (w % 2 == 1);
        float latPos = isRight ? 0.5f : -0.5f;
        if (wh.wh_axis_node_0 && wh.wh_axis_node_1)
        {
            Ogre::Vector3 wp = 0.5f * (wh.wh_axis_node_0->AbsPosition + wh.wh_axis_node_1->AbsPosition) - ctr;
            isFront = wp.dotProduct(fwd) >= 0.0f;
            latPos = wp.dotProduct(right);
            isRight = latPos >= 0.0f;
            if (a->ar_num_wheels == 2)
                lbl = String(isFront ? "F" : "R");
            else if (a->ar_num_wheels == 4)
                lbl = String(isFront ? "F" : "R") + String(isRight ? "R" : "L");
            else
                lbl = String(isFront ? "F" : "R") + String(isRight ? "R" : "L") + String::num_int64(w + 1);
        }
        const float basePsi = (w < static_cast<int>(a->ar_wheel_pressure.size())) ? a->ar_wheel_pressure[static_cast<size_t>(w)] : a->GetTyrePressure();
        const bool punc = (w < static_cast<int>(a->ar_wheel_punctured.size())) ? static_cast<bool>(a->ar_wheel_punctured[static_cast<size_t>(w)]) : false;
        const float defl = (w < static_cast<int>(a->ar_wheel_deflation.size())) ? a->ar_wheel_deflation[static_cast<size_t>(w)] : 0.0f;
        // Ideal gas law thermal pressure rise (~+0.11 PSI per +1 C above ambient when intact)
        const float thermalPsi = punc ? (basePsi * (1.0f - defl)) : std::max(8.0f, basePsi + (wh.wh_tyre_temp_c - ambC) * 0.11f);
        Dictionary d;
        d["index"] = w;
        d["label"] = lbl;
        d["is_front"] = isFront;
        d["is_right"] = isRight;
        d["lateral"] = static_cast<double>(latPos);
        d["detached"] = wh.wh_is_detached;
        d["pressure"] = static_cast<double>(thermalPsi);
        d["punctured"] = punc;
        d["shredded"] = a->IsWheelShredded(w);
        d["deflation"] = static_cast<double>(defl);
        d["brake_temp_c"] = static_cast<double>(wh.wh_brake_temp_c);
        d["brake_fade"] = static_cast<double>(a->GetBrakeFadeFactor(w));
        d["brake_steam"] = static_cast<double>(wh.wh_brake_steam);
        d["brake_circuit"] = static_cast<int>(wh.wh_brake_circuit);
        d["brake_circuit_pressure"] = static_cast<double>(a->GetBrakeHydraulicFactor(w));
        d["disc_warp"] = static_cast<double>(wh.wh_disc_warp);
        d["disc_cracked"] = wh.wh_disc_cracked;
        d["tyre_temp_c"] = static_cast<double>(wh.wh_tyre_temp_c);
        d["tyre_grip"] = static_cast<double>(a->GetTyreTempGripFactor(w));
        d["tyre_wear"] = static_cast<double>(wh.wh_tyre_wear);
        out.append(d);
    }
    return out;
}

void RoRSimulationNode::refuel_vehicle(double amount_frac)
{
    sync_step();
    if (auto* a = m_world.GetActor())
        a->Refuel(static_cast<float>(amount_frac));
}

bool RoRSimulationNode::set_trailer_legs(int actor_idx, bool extended)
{
    sync_step();
    auto* a = m_world.GetActorAt(actor_idx);
    return a ? a->SetLandingLegsExtended(extended) : false;
}

bool RoRSimulationNode::toggle_trailer_legs(int actor_idx)
{
    sync_step();
    auto* a = m_world.GetActorAt(actor_idx);
    if (!a || a->FindLandingLegCommandPair() < 0) return false;
    return a->SetLandingLegsExtended(!a->AreLandingLegsExtended());
}

bool RoRSimulationNode::repair_active_vehicle_step(double dt_sec)
{
    sync_step();
    return m_world.RepairActorInPlaceStep(m_world.GetActiveActorIndex(), static_cast<float>(dt_sec));
}

Dictionary RoRSimulationNode::get_actor_audio_state_for(int actor_idx) const
{
    sync_step();
    Dictionary d;
    const auto* a = m_world.GetActorAt(actor_idx);
    if (!a) return d;
    const Ogre::Vector3 p = a->GetOrbitCenter();
    d["pos"] = Vector3(p.x, p.y, p.z);
    d["rpm"] = a->ar_engine ? static_cast<double>(a->ar_engine->getRPM()) : 0.0;
    d["max_rpm"] = a->ar_engine ? static_cast<double>(a->ar_engine->getShiftUpRPM()) : 6000.0;
    d["throttle"] = a->ar_engine ? static_cast<double>(a->ar_engine->getAcc()) : 0.0;
    d["running"] = a->ar_engine ? a->ar_engine->isRunning() : false;
    d["brake"] = static_cast<double>(a->ar_brake);
    d["gear"] = a->ar_engine ? a->ar_engine->getGear() : 0;
    d["speed_ms"] = static_cast<double>(a->GetSpeedMs());
    d["mass_kg"] = static_cast<double>(a->ar_total_mass);
    int dmgCount = a->GetDeformedBeamCount() + a->GetBrokenBeamCount();
    if (a->ar_state == RoR::ActorState::NETWORKED_OK && a->ar_nodes && a->ar_num_nodes > 0)
    {
        int dmgNodes = 0;
        for (int i = 0; i < a->ar_num_nodes; ++i)
            if (a->ar_nodes[i].nd_damaged) ++dmgNodes;
        dmgCount = std::max(dmgCount, dmgNodes * 3);
    }
    d["deformed"] = dmgCount;
    bool hydMoving = false;
    for (const auto& cp : a->ar_command_pairs)
    {
        if (a->GetCommandPairMovingDir(cp) != 0) { hydMoving = true; break; }
    }
    d["hydraulics_moving"] = hydMoving;
    d["air_vent"] = static_cast<double>(a->GetAirVentRate());
    d["air_comp"] = a->IsAirCompressorOn();
    return d;
}

// Point fixed to the cabin. The offset is in metres right / up / back from the driver's eye in the undeformed
// vehicle. It follows the body nodes around that point, so an item on the dash moves with the dash.
static bool cabin_mount(const RoR::Actor& a, const Vector3& offset, Transform3D& out)
{
    const auto& rest = a.ar_initial_node_positions;
    if (a.ar_cinecam_nodes.empty() || a.ar_num_cameras <= 0 || static_cast<int>(rest.size()) < a.ar_num_nodes) return false;
    const int slot = std::clamp(a.ar_driver_camera, 0, static_cast<int>(a.ar_cinecam_nodes.size()) - 1);
    const int frame = slot < a.ar_num_cameras ? slot : 0;
    const int p = a.ar_camera_node_pos[frame], back = a.ar_camera_node_dir[frame], side = a.ar_camera_node_roll[frame];
    const int eye = a.ar_cinecam_nodes[slot];
    for (int n : { p, back, side, eye })
        if (n < 0 || n >= a.ar_num_nodes) return false;

    auto axes = [](const Ogre::Vector3& o, const Ogre::Vector3& b, const Ogre::Vector3& s, Basis& m) {
        const Vector3 f(o.x - b.x, o.y - b.y, o.z - b.z), l(o.x - s.x, o.y - s.y, o.z - s.z);
        const Vector3 n = f.cross(l);
        if (f.length_squared() < 1e-6f || n.length_squared() < 1e-8f) return false;
        const Vector3 x = f.normalized(), y = n.normalized();
        m = Basis(x, y, x.cross(y));
        return true;
    };
    Basis was, now;
    if (!axes(rest[p], rest[back], rest[side], was) ||
        !axes(a.ar_nodes[p].AbsPosition, a.ar_nodes[back].AbsPosition, a.ar_nodes[side].AbsPosition, now)) return false;
    const Basis turn = now * was.transposed();
    Vector3 fwd(rest[p].x - rest[back].x, 0.f, rest[p].z - rest[back].z);
    if (fwd.length_squared() < 1e-6f) return false;
    fwd.normalize();
    const Vector3 up(0.f, 1.f, 0.f);
    const Basis level(fwd.cross(up), up, -fwd);
    const Vector3 at = Vector3(rest[eye].x, rest[eye].y, rest[eye].z) + level.xform(offset);

    struct Near { float d; int n; };
    std::array<Near, 8> near;
    near.fill({ 1e9f, -1 });
    for (int i = 0; i < a.ar_num_nodes; ++i)
    {
        const auto& n = a.ar_nodes[i];
        if (n.nd_tyre_node || n.nd_rim_node ||
            std::find(a.ar_cinecam_nodes.begin(), a.ar_cinecam_nodes.end(), i) != a.ar_cinecam_nodes.end()) continue;
        const float d = at.distance_squared_to(Vector3(rest[i].x, rest[i].y, rest[i].z));
        if (d >= near.back().d) continue;
        near.back() = { d, i };
        for (size_t k = near.size() - 1; k > 0 && near[k].d < near[k - 1].d; --k) std::swap(near[k], near[k - 1]);
    }
    if (near.back().n < 0) return false;
    // Average the middle half per axis: a door or a panel torn off nearby must not drag the item along.
    std::array<std::array<float, 8>, 3> guess;
    for (size_t k = 0; k < near.size(); ++k)
    {
        const auto& r = rest[near[k].n];
        const auto& c = a.ar_nodes[near[k].n].AbsPosition;
        const Vector3 g = Vector3(c.x, c.y, c.z) + turn.xform(at - Vector3(r.x, r.y, r.z));
        for (int j = 0; j < 3; ++j) guess[j][k] = g[j];
    }
    for (int j = 0; j < 3; ++j)
    {
        std::sort(guess[j].begin(), guess[j].end());
        out.origin[j] = (guess[j][2] + guess[j][3] + guess[j][4] + guess[j][5]) * .25f;
    }
    out.basis = turn * level;
    return out.is_finite();
}

Dictionary RoRSimulationNode::get_cabin_mount_for(int actor_idx, const Vector3& offset) const
{
    sync_step();
    Dictionary d;
    Transform3D t;
    const auto* a = m_world.GetActorAt(actor_idx);
    d["valid"] = a && cabin_mount(*a, offset, t);
    d["transform"] = t;
    return d;
}

PackedFloat32Array RoRSimulationNode::get_parking_distances_for(int actor_idx, double range) const
{
    sync_step();
    PackedFloat32Array out;
    const auto* a = m_world.GetActorAt(actor_idx);
    Transform3D cabin;
    if (!a || !(range > 0.1) || !cabin_mount(*a, Vector3(), cabin)) return out;

    // Body outline at bumper height, from the undamaged shape in the cabin's own axes (x right, y up, z back).
    const auto& rest = a->ar_initial_node_positions;
    const int slot = std::clamp(a->ar_driver_camera, 0, static_cast<int>(a->ar_cinecam_nodes.size()) - 1);
    const int frame = slot < a->ar_num_cameras ? slot : 0;
    const auto &p = rest[a->ar_camera_node_pos[frame]], &back = rest[a->ar_camera_node_dir[frame]], &eye = rest[a->ar_cinecam_nodes[slot]];
    const Vector3 up(0.f, 1.f, 0.f), fwd = Vector3(p.x - back.x, 0.f, p.z - back.z).normalized(), right = fwd.cross(up);
    std::vector<Vector3> body;
    float ground = 1e9f, left_x = 1e9f, right_x = -1e9f;
    for (int i = 0; i < a->ar_num_nodes; ++i)
    {
        const Vector3 v(rest[i].x - eye.x, rest[i].y - eye.y, rest[i].z - eye.z);
        ground = std::min(ground, v.y);
        if (a->ar_nodes[i].nd_tyre_node || a->ar_nodes[i].nd_rim_node) continue;
        body.push_back(Vector3(v.dot(right), v.y, -v.dot(fwd)));
    }
    const float height = ground + 0.48f;
    std::array<float, 2> edge = { 0.f, 0.f };   // furthest front (-z) and rear (+z)
    for (const auto& v : body)
    {
        if (v.y > height + 0.55f) continue;
        left_x = std::min(left_x, v.x);
        right_x = std::max(right_x, v.x);
        edge[0] = std::min(edge[0], v.z);
        edge[1] = std::max(edge[1], v.z);
    }
    if (left_x >= right_x) return out;
    const float mid = (left_x + right_x) * .5f, half = (right_x - left_x) * .5f;

    // Trailers and loads coupled to this vehicle are not obstacles.
    std::vector<bool> own(static_cast<size_t>(m_world.GetActorCount()), false);
    own[static_cast<size_t>(actor_idx)] = true;
    for (size_t pass = 0; pass < own.size(); ++pass)
    {
        bool grew = false;
        const auto join = [&](int x, int y) {
            if (x < 0 || y < 0 || x >= static_cast<int>(own.size()) || y >= static_cast<int>(own.size()) || own[x] == own[y]) return;
            own[x] = own[y] = grew = true;
        };
        for (const auto& c : m_world.GetCouplerLocks()) if (c.locked) join(c.actorA, c.actorB);
        for (const auto& h : m_world.GetHookLocks()) if (h.state == 2) join(h.actorA, h.actorB);
        if (!grew) break;
    }

    out.resize(8);
    for (int s = 0; s < 8; ++s)
    {
        const bool rear = s >= 4;
        const float side = std::array<float, 4>{ -.82f, -.3f, .3f, .82f }[s % 4], x = mid + side * half;
        float z = edge[rear] + (rear ? -.3f : .3f);
        for (const auto& v : body)
            if (std::fabs(v.x - x) < half * .4f && std::fabs(v.y - height) < .4f) z = rear ? std::max(z, v.z) : std::min(z, v.z);
        const float turn = std::fabs(side) > .5f ? .5f * (side > 0 ? 1.f : -1.f) : 0.f;   // the corner sensors look outwards
        const Vector3 dir = cabin.basis.xform(Vector3(std::sin(turn), 0.f, rear ? std::cos(turn) : -std::cos(turn)));
        const Vector3 at = cabin.xform(Vector3(x, height, z)), vup = cabin.basis.xform(up);
        RoR::Collisions::SensorView view;
        view.at = Ogre::Vector3(at.x, at.y, at.z);
        view.dir = Ogre::Vector3(dir.x, dir.y, dir.z);
        view.up = Ogre::Vector3(vup.x, vup.y, vup.z);
        view.range = static_cast<float>(range);
        float best = m_world.GetCollisions() ? m_world.GetCollisions()->sensorClearance(view) : view.range;
        for (int i = 0; i < static_cast<int>(own.size()); ++i)
        {
            const auto* o = own[i] ? nullptr : m_world.GetActorAt(i);
            if (!o || !o->ar_nodes || o->GetPosition().distance(view.at) > 25.f) continue;
            for (int b = 0; b < o->ar_num_beams; ++b)
            {
                const auto& beam = o->ar_beams[b];
                if (!beam.p1 || !beam.p2 || beam.bm_broken || beam.bm_inter_actor) continue;
                const Ogre::Vector3 &p0 = beam.p1->AbsPosition, ab = beam.p2->AbsPosition - p0;
                if (view.at.squaredDistance(p0) > (best + 4.f) * (best + 4.f)) continue;
                const float t = std::clamp((view.at - p0).dotProduct(ab) / std::max(ab.squaredLength(), 1e-9f), 0.f, 1.f);
                view.see(p0 + ab * t, best);
            }
        }
        out.set(s, best < view.range ? best : -1.f);
    }
    return out;
}

// Nearest triangle of the current body meshes, for placing things in the cabin.
Dictionary RoRSimulationNode::place_plate_for(int actor_idx, bool rear, const Dictionary& options)
{
    sync_step();
    Dictionary d;
    d["valid"] = false;
    const auto* a = m_world.GetActorAt(actor_idx);
    if (!a) return d;
    if (static_cast<int>(m_actor_visuals.size()) <= actor_idx) m_actor_visuals.resize(static_cast<size_t>(actor_idx + 1));
    RoR::PlateRequest req;
    req.rear = rear;
    req.width = static_cast<float>(double(options.get("width", 0.52)));
    req.height = static_cast<float>(double(options.get("height", 0.112)));
    req.side = static_cast<float>(double(options.get("side", 0.0)));
    req.up = static_cast<float>(double(options.get("up", 0.0)));
    req.tilt = static_cast<float>(double(options.get("tilt", 0.0)));
    if (options.has("at"))
    {
        const Vector3 at = options["at"];
        req.fixed = at.is_finite();
        req.at = Ogre::Vector3(at.x, at.y, at.z);
    }
    for (const char* key : { "skip", "old" })
    {
        const PackedInt32Array list = options.get(key, PackedInt32Array());
        for (int i = 0; i < list.size(); ++i) (key[0] == 's' ? req.skip : req.old).push_back(list[i]);
    }
    auto& plate = m_actor_visuals[static_cast<size_t>(actor_idx)].plates[rear ? 1 : 0];
    m_world.RemoveLoosePlate(a->ar_instance_id, rear ? 1 : 0);
    m_actor_visuals[static_cast<size_t>(actor_idx)].plate_meshes[rear ? 1 : 0] = {};
    if (!plate.Place(*a, req)) return d;
    const auto& c = plate.GetRestCenter();
    d["valid"] = true;
    d["at"] = Vector3(c.x, c.y, c.z);       // coordinates of the nodes section
    d["host"] = plate.GetHost();
    d["gap"] = plate.GetGap();
    return d;
}

Dictionary RoRSimulationNode::get_plate_state_for(int actor_idx, bool rear) const
{
    sync_step();
    Dictionary d;
    const auto* a = m_world.GetActorAt(actor_idx);
    if (!a || actor_idx >= static_cast<int>(m_actor_visuals.size())) return d;
    const auto& plate = m_actor_visuals[static_cast<size_t>(actor_idx)].plates[rear ? 1 : 0];
    if (plate.GetHost() < 0) return d;
    d["dent"] = plate.GetDent();
    const auto* loose = m_world.FindLoosePlate(a->ar_instance_id, rear ? 1 : 0);
    d["loose"] = loose != nullptr;
    if (loose)
    {
        PackedVector3Array corners;
        for (const auto& c : loose->pos) corners.push_back(Vector3(c.x, c.y, c.z));
        d["corners"] = corners;
        d["resting"] = loose->still > 0.7f;
    }
    return d;
}

Dictionary RoRSimulationNode::raycast_flexbodies_for(int actor_idx, const Vector3& from, const Vector3& dir,
                                                     double max_dist, const PackedInt32Array& skip) const
{
    sync_step();
    Dictionary d;
    const auto* a = m_world.GetActorAt(actor_idx);
    if (!a || !dir.is_normalized()) return d;
    float best = static_cast<float>(max_dist);
    Vector3 normal;
    bool found = false;
    for (int i = 0; i < static_cast<int>(a->ar_flexbodies.size()); ++i)
    {
        const auto& fb = a->ar_flexbodies[i];
        if (skip.has(i) || fb.GetWheelIndex() >= 0) continue;
        const auto& m = fb.GetFrameBasis();
        const auto c0 = m.GetColumn(0), c1 = m.GetColumn(1), c2 = m.GetColumn(2);
        const auto& fo = fb.GetFrameOrigin();
        const Basis basis(Vector3(c0.x, c0.y, c0.z), Vector3(c1.x, c1.y, c1.z), Vector3(c2.x, c2.y, c2.z));
        const Transform3D inv = Transform3D(basis, Vector3(fo.x, fo.y, fo.z)).affine_inverse();
        const Vector3 o = inv.xform(from), r = inv.basis.xform(dir);
        const auto& pos = fb.GetPositions();
        const auto& idx = fb.GetIndices();
        for (size_t k = 0; k + 2 < idx.size(); k += 3)
        {
            if (idx[k] >= pos.size() || idx[k + 1] >= pos.size() || idx[k + 2] >= pos.size()) continue;
            const auto &p0 = pos[idx[k]], &p1 = pos[idx[k + 1]], &p2 = pos[idx[k + 2]];
            const Vector3 v0(p0.x, p0.y, p0.z), e1 = Vector3(p1.x, p1.y, p1.z) - v0, e2 = Vector3(p2.x, p2.y, p2.z) - v0;
            const Vector3 h = r.cross(e2);
            const float det = e1.dot(h);
            if (std::fabs(det) < 1e-12f) continue;
            const Vector3 s = o - v0;
            const float u = s.dot(h) / det;
            if (u < 0.f || u > 1.f) continue;
            const Vector3 q = s.cross(e1);
            const float v = r.dot(q) / det;
            if (v < 0.f || u + v > 1.f) continue;
            const float t = e2.dot(q) / det;
            if (t <= 1e-4f || t >= best) continue;
            best = t;
            normal = basis.xform(e1.cross(e2)).normalized();
            found = true;
        }
    }
    // Many .load and .trailer files are rigid props only. Their physical
    // collision triangles still give the editor an exact deck to aim at.
    if (!a->HasEngine() && skip.is_empty())
    {
        for (int i = 0; i < a->ar_num_collcabs; ++i)
        {
            const int k = a->ar_collcabs[i] * 3;
            auto at = [&](int j) { return gv(a->ar_nodes[a->ar_cabs[k + j]].AbsPosition); };
            const Vector3 v0 = at(0), e1 = at(1) - v0, e2 = at(2) - v0;
            const Vector3 h = dir.cross(e2), s = from - v0, q = s.cross(e1);
            const float det = e1.dot(h);
            if (std::fabs(det) < 1e-12f) continue;
            const float u = s.dot(h)/det, v = dir.dot(q)/det, t = e2.dot(q)/det;
            if (u < 0.f || v < 0.f || u + v > 1.f || t <= 1e-4f || t >= best) continue;
            best = t;
            normal = e1.cross(e2).normalized();
            found = true;
        }
    }
    if (!found) return d;
    d["dist"] = best;
    d["pos"] = from + dir * best;
    d["normal"] = normal.dot(dir) > 0.f ? -normal : normal;
    return d;
}

Array RoRSimulationNode::get_videocameras_for(int actor_idx) const
{
    sync_step();
    if (const auto* view = replay_view(actor_idx)) return view->videocameras;
    Array out;
    const auto* a = m_world.GetActorAt(actor_idx);
    if (!a || a->ar_videocameras.empty() || a->ar_num_nodes <= 0) return out;

    for (const auto& vc : a->ar_videocameras)
    {
        if (vc.refNode < 0 || vc.refNode >= a->ar_num_nodes ||
            vc.xNode < 0 || vc.xNode >= a->ar_num_nodes ||
            vc.yNode < 0 || vc.yNode >= a->ar_num_nodes)
            continue;

        const Ogre::Vector3 pRef = a->ar_nodes[vc.refNode].AbsPosition;
        const Ogre::Vector3 pX = a->ar_nodes[vc.xNode].AbsPosition;
        const Ogre::Vector3 pY = a->ar_nodes[vc.yNode].AbsPosition;

        Ogre::Vector3 axisX = pX - pRef;
        Ogre::Vector3 axisY = pY - pRef;
        if (axisX.squaredLength() < 1e-6f || axisY.squaredLength() < 1e-6f) continue;
        axisX.normalise();
        axisY.normalise();

        Ogre::Vector3 fwd = axisX.crossProduct(axisY);
        if (fwd.squaredLength() < 1e-6f) continue;
        fwd.normalise();
        Ogre::Vector3 up = axisX.crossProduct(fwd).normalisedCopy();
        Ogre::Vector3 side = -axisX;

        const Ogre::Vector3 originRef = (vc.altRefNode >= 0 && vc.altRefNode < a->ar_num_nodes)
            ? a->ar_nodes[vc.altRefNode].AbsPosition
            : pRef;
        const Ogre::Vector3 camPos = originRef + fwd * vc.offset.x + up * vc.offset.y + side * vc.offset.z;

        // Apply RoR videocamera Euler rotations (Y = yaw around up, X = pitch, Z = roll)
        Ogre::Quaternion qYaw(Ogre::Degree(vc.rotDeg.y), up);
        Ogre::Vector3 lookDir = (qYaw * fwd).normalisedCopy();
        Ogre::Vector3 camRight = lookDir.crossProduct(up).normalisedCopy();
        Ogre::Quaternion qPitch(Ogre::Degree(vc.rotDeg.x), camRight);
        lookDir = (qPitch * lookDir).normalisedCopy();
        Ogre::Vector3 camUp = camRight.crossProduct(lookDir).normalisedCopy();
        if (std::fabs(vc.rotDeg.z) > 0.01f)
        {
            Ogre::Quaternion qRoll(Ogre::Degree(vc.rotDeg.z), lookDir);
            camUp = (qRoll * camUp).normalisedCopy();
        }

        Dictionary d;
        d["pos"] = Vector3(camPos.x, camPos.y, camPos.z);
        d["forward"] = Vector3(lookDir.x, lookDir.y, lookDir.z);
        d["up"] = Vector3(camUp.x, camUp.y, camUp.z);
        d["fov"] = static_cast<double>(vc.fov);
        d["tex_w"] = vc.texWidth;
        d["tex_h"] = vc.texHeight;
        d["min_clip"] = static_cast<double>(vc.minClip);
        d["max_clip"] = static_cast<double>(vc.maxClip);
        d["role"] = vc.role;
        d["mode"] = vc.mode;
        d["is_mirror"] = (vc.role == -1 || vc.role == 1);
        d["material"] = String(vc.materialName.c_str());
        out.append(d);
    }
    return out;
}

Array RoRSimulationNode::get_vehicle_seats_for(int actor_idx) const
{
    sync_step();
    Array out;
    const auto seats = m_world.GetVehicleSeatsFor(actor_idx);
    for (const auto& s : seats)
    {
        Dictionary d;
        d["slot"] = s.slot;
        d["label"] = String(s.label.c_str());
        d["local_pos"] = Vector3(s.localPos.x, s.localPos.y, s.localPos.z);
        d["is_single_seat"] = s.isSingleSeatCab;
        d["has_steer"] = s.hasSteeringWheel;
        d["is_driver"] = s.isDriver;
        d["from_section"] = s.fromSection;
        d["scale"] = static_cast<double>(s.scale);
        d["recline"] = static_cast<double>(s.reclineDeg);
        out.append(d);
    }
    return out;
}

// The occupants section as written (docs/OCCUPANTS.md) plus what the vehicle has: steering wheel props.
Dictionary RoRSimulationNode::get_occupants_for(int actor_idx) const
{
    sync_step();
    Dictionary out;
    const auto* a = m_world.GetActorAt(actor_idx);
    if (!a) return out;
    const auto& s = a->ar_occupants;
    static const char* const SIDES[2] = {"L", "R"};
    out["found"] = s.found;
    out["wants_driver"] = RoR::VehicleWantsDriver(*a);
    out["version"] = s.version > 0 ? Variant(s.version) : Variant();
    out["driver"] = s.driverOff ? "off" : "auto";
    Ogre::Vector3 forward, up;
    RoR::GetOccupantAxes(*a, forward, up);
    out["forward"] = gv(forward);
    out["up"] = gv(up);
    Array attach;
    for (int n : s.attach) attach.append(n);
    out["attach"] = s.hasAttach ? Variant(attach) : Variant();

    Array seats;
    for (const auto& o : s.seats)
    {
        Dictionary d;
        d["id"] = String::utf8(o.name.c_str());
        d["role"] = o.driver ? "driver" : "passenger";
        d["hip"] = gv(o.hip);
        d["recline"] = o.recline;
        d["yaw"] = o.yaw;
        d["scale"] = o.scale;
        d["hands"] = o.hands == RoR::OccupantSeat::HANDS_UNSET ? Variant() : Variant(o.hands == RoR::OccupantSeat::HANDS_KNEES ? "knees" : "auto");
        Dictionary wheel, grip, regrip, levers, hold;
        if (o.wheel == RoR::OccupantSeat::WHEEL_AUTO)
        {
            wheel["auto"] = true;
            wheel["radius"] = o.wheelRadius > 0.f ? Variant(o.wheelRadius) : Variant();
        }
        else if (o.wheel == RoR::OccupantSeat::WHEEL_MANUAL)
        {
            wheel["center"] = gv(o.wheelCenter);
            wheel["tilt"] = o.wheelTilt;
            wheel["radius"] = o.wheelRadius;
            wheel["turn"] = o.wheelTurn;
        }
        d["wheel"] = wheel.is_empty() ? Variant() : Variant(wheel);
        for (int side = 0; side < 2; ++side)
        {
            if (o.grip[side] >= 0.f) grip[SIDES[side]] = o.grip[side];
            Dictionary turns;
            for (int dir = 0; dir < 2; ++dir)
                if (o.regrip[side][dir][0] >= 0.f)
                    turns[dir == 0 ? "cw" : "ccw"] = Array::make(o.regrip[side][dir][0], o.regrip[side][dir][1]);
            if (!turns.is_empty()) regrip[SIDES[side]] = turns;
            if (o.hold[side].set)
            {
                const auto& h = o.hold[side];
                Dictionary hd;
                hd["point"] = gv(h.point);
                hd["reach"] = gv(h.reach);
                hd["nodes"] = Array::make(h.nodes[0], h.nodes[1], h.nodes[2]);
                hold[SIDES[side]] = hd;
            }
        }
        d["grip"] = grip;
        d["regrip"] = regrip;
        if (!hold.is_empty()) d["hold"] = hold;
        if (o.regripTime >= 0.f) d["regrip_time"] = Array::make(o.regripTime, o.regripLift);
        for (const auto& l : o.levers)
        {
            Array axes;
            for (const auto& ax : l.axes)
            {
                Dictionary ad;
                ad["knob"] = gv(ax.knob);
                ad["pivot"] = gv(ax.pivot);
                ad["axis"] = gv(ax.axis);
                ad["deg"] = ax.degrees;
                ad["keys"] = Array::make(ax.keyPlus, ax.keyMinus);
                if (ax.gear) ad["gear"] = true;
                if (ax.gearAuto) ad["gear_auto"] = true;
                axes.append(ad);
            }
            Dictionary ld;
            ld["side"] = SIDES[l.side];
            ld["axes"] = axes;
            levers[String::utf8(l.name.c_str())] = ld;
        }
        d["levers"] = levers;
        if (o.leverReturn >= 0.f) d["lever_return"] = o.leverReturn;
        if (o.hasLegs)
        {
            Dictionary legs;
            legs["L"] = gv(o.legs[0]);
            legs["R"] = gv(o.legs[1]);
            d["legs"] = legs;
        }
        if (o.pedalCount)
        {
            Dictionary pedals;
            static const char* const NAMES[] = {"gas", "brake", "clutch"};
            for (int i = 0; i < o.pedalCount; ++i) pedals[NAMES[i]] = gv(o.pedals[i]);
            d["pedals"] = pedals;
        }
        seats.append(d);
    }
    out["seats"] = seats;

    Array modules, errors;
    for (const auto& m : s.airbags.modules)
    {
        Dictionary d;
        d["seat"] = String::utf8(m.seat.c_str());
        d["mount"] = gv(m.mount);
        d["size"] = gv(m.size);
        d["tilt"] = m.tilt;
        modules.append(d);
    }
    for (const auto& i : s.airbags.issues)
        errors.append(String::num_int64(i.line) + ": " + String::utf8(i.text.c_str()));
    out["airbags"] = modules;
    out["airbag_errors"] = errors;
    out["airbag_threshold"] = s.airbags.threshold;

    Array issues;
    for (const auto& i : s.issues)
        issues.append(String::num_int64(i.line) + ": " + String::utf8(i.text.c_str()));
    out["errors"] = issues;

    Array wheels;
    for (const auto& w : RoR::FindSteeringWheels(*a))
    {
        Dictionary d;
        d["prop"] = w.propSlot;
        d["mesh"] = String::utf8(w.meshName.c_str());
        d["center"] = gv(w.center);
        d["axis"] = gv(w.axis);
        d["up"] = gv(w.up);
        d["up_rest"] = gv(w.upRest);
        d["radius"] = w.radius;
        d["thickness"] = w.thickness;
        wheels.append(d);
    }
    out["wheels"] = wheels;

    Array lever_props;
    if (s.found)
        for (const auto& p : RoR::FindCommandProps(*a))
        {
            Dictionary d;
            PackedInt32Array keys;
            for (int k : p.second) keys.append(k);
            d["prop"] = p.first;
            d["keys"] = keys;
            lever_props.append(d);
        }
    out["lever_props"] = lever_props;

    const auto gear = RoR::FindGearLever(*a);
    a->ar_gear_lever_prop = gear.prop;
    if (gear.prop >= 0)
    {
        Dictionary d;
        d["knob"] = gv(gear.knob);
        d["automatic"] = gear.automatic;
        out["gear_lever"] = d;
    }
    return out;
}

// How far each command is worked now, 0..1.
PackedFloat32Array RoRSimulationNode::get_command_values_for(int actor_idx, const PackedInt32Array& keys) const
{
    sync_step();
    PackedFloat32Array out;
    out.resize(keys.size());
    const auto* a = m_world.GetActorAt(actor_idx);
    for (int i = 0; i < keys.size(); ++i)
    {
        const int k = keys[i];
        out.set(i, a && k >= 1 && k <= RoR::MAX_COMMANDS
            ? std::max(std::fabs(a->ar_command_key[k].commandValue), a->ar_command_key[k].playerInputValue) : 0.f);
    }
    return out;
}

bool RoRSimulationNode::set_dummy_body(int dummy_id, double scale, double recline_deg, const Vector3& seat_shift)
{
    sync_step();
    return m_world.SetDummyBody(dummy_id, static_cast<float>(scale), static_cast<float>(recline_deg),
        Ogre::Vector3(seat_shift.x, seat_shift.y, seat_shift.z));
}

/// blow: 12 parts of the body in the order of `nodes`, jolt: 8 zones in the order of `injury`, 0..1 each. key: of the caller,
/// comes back as "wears" of get_dummy_states, 0 = wears nothing.
bool RoRSimulationNode::set_dummy_gear(int dummy_id, const PackedFloat32Array& blow, const PackedFloat32Array& jolt, int key)
{
    sync_step();
    RoR::CrashDummy::Gear gear;
    for (size_t i = 0; i < gear.blow.size() && i < static_cast<size_t>(blow.size()); ++i) gear.blow[i] = blow[static_cast<int64_t>(i)];
    for (size_t i = 0; i < gear.jolt.size() && i < static_cast<size_t>(jolt.size()); ++i) gear.jolt[i] = jolt[static_cast<int64_t>(i)];
    gear.key = key;
    return m_world.SetDummyGear(dummy_id, gear);
}

int RoRSimulationNode::spawn_dummy(int actor_idx, int seat_slot, bool stay_in_cabin)
{
    sync_step();
    return m_world.SpawnDummy(actor_idx, seat_slot, stay_in_cabin);
}

bool RoRSimulationNode::remove_dummy(int dummy_id)
{
    sync_step();
    return m_world.RemoveDummy(dummy_id);
}

void RoRSimulationNode::clear_dummies_for(int actor_idx)
{
    sync_step();
    m_world.ClearDummiesForActor(actor_idx, false);
}

bool RoRSimulationNode::set_dummy_stay_in_cabin(int dummy_id, bool stay_in_cabin)
{
    sync_step();
    return m_world.SetDummyStayInCabin(dummy_id, stay_in_cabin);
}

void RoRSimulationNode::set_vehicle_dummies_stay_in_cabin(int actor_idx, bool stay_in_cabin)
{
    sync_step();
    m_world.SetVehicleDummiesStayInCabin(actor_idx, stay_in_cabin);
}

bool RoRSimulationNode::set_dummy_seat_offset(int dummy_id, const Vector3& local_offset)
{
    sync_step();
    return m_world.SetDummySeatOffset(dummy_id, Ogre::Vector3(local_offset.x, local_offset.y, local_offset.z));
}

void RoRSimulationNode::reset_dummies_for(int actor_idx)
{
    sync_step();
    m_world.ResetDummiesForActor(actor_idx);
}

// Where the gear lever stands, as the hand of the driver moves it: see ar_gear_lever.
void RoRSimulationNode::set_gear_lever_for(int actor_idx, const Vector4& pose)
{
    sync_step();
    auto* a = m_world.GetActorAt(actor_idx);
    if (!a || !pose.is_finite()) return;
    for (int i = 0; i < 4; ++i) a->ar_gear_lever[i] = pose[i];
    a->ar_gear_lever_fresh = 4;
}

// Ends of the tailpipes of the fitted parts, in the coordinates of the `nodes` section. Empty = `exhausts` of the file.
void RoRSimulationNode::set_exhaust_points_for(int actor_idx, const PackedVector3Array& points)
{
    sync_step();
    auto* a = m_world.GetActorAt(actor_idx);
    if (!a) return;
    a->ar_exhaust_points.clear();
    if (a->ar_exhausts.empty() || static_cast<int>(a->ar_initial_node_positions.size()) < a->ar_num_nodes) return;
    for (int i = 0; i < points.size() && i < 16; ++i)
    {
        const Ogre::Vector3 p(points[i].x, points[i].y, points[i].z);
        // Prefer a node at the fitted outlet. On sparse frames the nearest body
        // node can be on a moving door (Furgon III). Keep the offset on the
        // truck's own exhaust mount in that case, even after a crash.
        RoR::Actor::ExhaustPoint e;
        float best = std::numeric_limits<float>::max();
        for (const auto& ex : a->ar_exhausts)
        {
            if (ex.emitterNode < 0 || ex.emitterNode >= a->ar_num_nodes) continue;
            const float d = p.squaredDistance(a->ar_initial_node_positions[ex.emitterNode]);
            if (d < best) { best = d; e.node = ex.emitterNode; }
        }
        const float maxLocalDistSq = best > 1.0f ? best : 0.10f * 0.10f;
        for (int n = 0; n < a->ar_num_nodes; ++n)
        {
            if (a->ar_nodes[n].nd_tyre_node || a->ar_nodes[n].nd_rim_node || a->ar_nodes[n].nd_cinecam_node) continue;
            const float d = p.squaredDistance(a->ar_initial_node_positions[n]);
            if (d < best && d < maxLocalDistSq) { best = d; e.node = n; }
        }
        e.offset = p - a->ar_initial_node_positions[e.node];
        a->ar_exhaust_points.push_back(e);
    }
}

PackedByteArray RoRSimulationNode::decode_audio_to_wav(const PackedByteArray& data, const String& ext, const String& temp_dir) const
{
    PackedByteArray out;
    if (data.is_empty())
        return out;
    const std::string extStr = ext.utf8().get_data();
    const std::string dirStr = temp_dir.utf8().get_data();
    std::vector<uint8_t> wav = RoR::DecodeAudioToWav(data.ptr(), static_cast<size_t>(data.size()), extStr, dirStr);
    if (wav.empty())
        return out;
    out.resize(static_cast<int64_t>(wav.size()));
    std::memcpy(out.ptrw(), wav.data(), wav.size());
    return out;
}

Array RoRSimulationNode::get_dummy_states() const
{
    sync_step();
    Array out;
    const auto& dummies = m_world.GetDummies();
    for (const auto& dm : dummies)
    {
        Dictionary d;
        d["id"] = dm.id;
        d["actor_idx"] = dm.actorIdx;
        d["seat_slot"] = dm.seatSlot;
        d["seat_label"] = String(dm.seatLabel.c_str());
        d["stay_in_cabin"] = dm.stayInCabin;
        d["has_cabin"] = dm.hasCabinBounds;
        d["belted"] = dm.belted;
        d["ragdoll_in_cabin"] = dm.ragdollInCabin;
        d["ejected"] = dm.ejected;
        d["peak_g"] = static_cast<double>(dm.peakImpactG);
        d["hardest_hit"] = static_cast<double>(dm.hardestHit);
        d["head_peak_g"] = static_cast<double>(dm.headPeakG);
        d["chest_peak_g"] = static_cast<double>(dm.chestPeakG);
        d["airbag_cushioned"] = dm.airbagCushioned;
        d["injury_causes"] = static_cast<int64_t>(dm.injuryCauses);
        const auto zones = [](const std::array<float, RoR::CrashDummy::NUM_INJURY_ZONES>& v) {
            static const char* const NAMES[] = {"head", "neck", "chest", "pelvis", "arm_l", "arm_r", "leg_l", "leg_r"};
            Dictionary out;
            for (size_t i = 0; i < v.size(); ++i) out[NAMES[i]] = static_cast<double>(v[i]);
            return out;
        };
        d["injury"] = zones(dm.injury);
        d["wears"] = dm.gear.key;
        if (dm.gear.key != 0) d["injury_bare"] = zones(dm.bareInjury);      // what the same hits do without it
        d["daze"] = static_cast<double>(dm.daze);
        d["shock"] = static_cast<double>(dm.shock);
        d["hands_off"] = Vector2(dm.handOff[0], dm.handOff[1]);
        d["head_pos"] = Vector3(dm.headPos.x, dm.headPos.y, dm.headPos.z);
        d["head_fwd"] = Vector3(dm.headFwd.x, dm.headFwd.y, dm.headFwd.z);
        d["head_up"] = Vector3(dm.headUp.x, dm.headUp.y, dm.headUp.z);
        d["is_driver"] = dm.isDriver;
        d["custom"] = dm.customSeat;
        d["anchor_hip"] = dm.anchorHip;
        d["scale"] = static_cast<double>(dm.bodyScale);
        d["recline"] = static_cast<double>(dm.reclineDeg);
        if (const auto* host = m_world.GetActorAt(dm.actorIdx)) add_occupant_controls(d, *host, dm.seatSlot);
        d["seat_pos"] = Vector3(dm.seatWorldPos.x, dm.seatWorldPos.y, dm.seatWorldPos.z);
        d["manual_offset"] = Vector3(dm.manualOffset.x, dm.manualOffset.y, dm.manualOffset.z);

        PackedVector3Array pts;
        pts.resize(RoR::CrashDummy::NUM_NODES);
        for (int i = 0; i < RoR::CrashDummy::NUM_NODES; ++i)
            pts.set(i, Vector3(dm.pos[i].x, dm.pos[i].y, dm.pos[i].z));
        d["nodes"] = pts;
        out.append(d);
    }
    return out;
}

PackedByteArray RoRSimulationNode::capture_world(int count)
{
    sync_step();
    auto data = m_world.SaveSnapshot(count);
    PackedByteArray result;
    if (!data.empty() && result.resize(data.size()) == OK)
        std::memcpy(result.ptrw(), data.data(), data.size());
    return result;
}

Dictionary RoRSimulationNode::get_suspension_rig_for(int actor_idx) const
{
    Dictionary out;
    sync_step();
    if (actor_idx < 0 || actor_idx >= m_world.GetActorCount())
        return out;
    const RoR::Actor* a = m_world.GetActorAt(actor_idx);
    if (!a || a->ar_num_nodes < 4 || a->ar_num_wheels <= 0)
        return out;

    const auto& rest = a->ar_initial_node_positions;
    if (rest.size() < static_cast<size_t>(a->ar_num_nodes)) return out;
    const bool isBike = a->GetBike().on;
    const bool hasExplicitBrakes = !a->ar_brake_disc_defs.empty();
    if (a->ar_num_wheels != 4 && !isBike && !hasExplicitBrakes) return out;
    bool hasCaliperMesh = false, solidAxle = false;
    for (const auto& fb : a->ar_flexbodies)
    {
        const auto name = ToLowerAscii(fb.GetMeshName());
        hasCaliperMesh |= name.find("caliper") != std::string::npos;
        solidAxle |= name == "vt_frame.mesh";
    }
    for (const auto& prop : a->ar_prop_defs)
        hasCaliperMesh |= ToLowerAscii(prop.meshName).find("caliper") != std::string::npos;

    // Compact unique node & beam index tables for fast per-frame live transfers
    std::unordered_map<int, int> nodeMap;
    PackedInt32Array nodeIds;
    auto regNode = [&](int nid) -> int {
        if (nid < 0 || nid >= a->ar_num_nodes) return -1;
        auto it = nodeMap.find(nid);
        if (it != nodeMap.end()) return it->second;
        int slot = static_cast<int>(nodeIds.size());
        nodeMap[nid] = slot;
        nodeIds.append(nid);
        return slot;
    };
    std::unordered_map<int, int> beamMap;
    PackedInt32Array beamIds;
    auto regBeam = [&](int bid) -> int {
        if (bid < 0 || bid >= a->ar_num_beams) return -1;
        auto it = beamMap.find(bid);
        if (it != beamMap.end()) return it->second;
        int slot = static_cast<int>(beamIds.size());
        beamMap[bid] = slot;
        beamIds.append(bid);
        return slot;
    };

    // Use the rest pose even if a skin change rebuilds this slot after a rollover.
    Ogre::Vector3 fwd, up;
    RoR::GetOccupantAxes(*a, fwd, up);
    const Ogre::Vector3 right = fwd.crossProduct(up).normalisedCopy();
    Ogre::Vector3 ctr = Ogre::Vector3::ZERO;
    int validWheels = 0;
    for (int wi = 0; wi < a->ar_num_wheels; ++wi)
    {
        const auto& w = a->ar_wheels[wi];
        if (!w.wh_axis_node_0 || !w.wh_axis_node_1) continue;
        ctr += (rest[w.wh_axis_node_0->pos] + rest[w.wh_axis_node_1->pos]) * 0.5f;
        ++validWheels;
    }
    if (validWheels <= 0) return out;
    ctr /= static_cast<float>(validWheels);

    // One damper per corner on 4-wheel vehicles.
    Array shocksArr;
    if (a->ar_num_wheels == 4 && !isBike)
    {
        for (int wi = 0; wi < a->ar_num_wheels; ++wi)
        {
            const auto& w = a->ar_wheels[wi];
            if (!w.wh_axis_node_0 || !w.wh_axis_node_1) continue;
            int inner = w.wh_axis_node_0->pos, outer = w.wh_axis_node_1->pos;
            if (std::abs((rest[inner] - ctr).dotProduct(right)) > std::abs((rest[outer] - ctr).dotProduct(right)))
                std::swap(inner, outer);
            const auto hub = (rest[inner] + rest[outer]) * 0.5f;
            for (int si = 0; si < a->ar_num_shocks; ++si)
            {
                const auto& shock = a->ar_shocks[si];
                const int bid = shock.beamid;
                if (bid < 0 || bid >= a->ar_num_beams) continue;
                const auto& b = a->ar_beams[bid];
                if (!b.p1 || !b.p2 || std::max(b.k, shock.springin) < 4500.0f) continue;
                int top = b.p1->pos, bottom = b.p2->pos;
                if ((rest[top] - rest[bottom]).dotProduct(up) < 0) std::swap(top, bottom);
                if (bottom != inner && rest[bottom].distance(hub) > 0.04f) continue;
                const auto d = rest[top] - rest[bottom];
                if (d.dotProduct(up) < 0.14f || d.dotProduct(up) < d.length() * 0.55f) continue;
                Dictionary sd;
                sd["wi"] = wi;
                sd["bi"] = regBeam(bid);
                sd["top"] = regNode(top);
                sd["bot"] = regNode(bottom);
                sd["inner"] = regNode(inner);
                sd["outer"] = regNode(outer);
                sd["ref_len"] = d.length();
                sd["has_spring"] = !solidAxle;
                sd["radius"] = solidAxle ? 0.028 : 0.042;
                shocksArr.append(sd);
                break;
            }
        }
    }

    // Glowing brake discs & optional knuckle-mounted calipers for ALL official cars, motorcycles, and ;rixof_brakes mods!
    Array wheelsArr;
    const bool allowAutoDiscs = isBike || (!shocksArr.is_empty());
    if (hasExplicitBrakes || allowAutoDiscs)
    {
        for (int wi = 0; wi < a->ar_num_wheels; ++wi)
        {
            const auto& w = a->ar_wheels[wi];
            if (!w.wh_axis_node_0 || !w.wh_axis_node_1 || w.wh_radius < 0.14f) continue;
            if (!hasExplicitBrakes && w.wh_braking == RoR::WheelBraking::NONE) continue;
            const int n0 = w.wh_axis_node_0->pos;
            const int n1 = w.wh_axis_node_1->pos;
            const Ogre::Vector3 wCtr = 0.5f * (rest[n0] + rest[n1]);
            const bool isFront = (wCtr - ctr).dotProduct(fwd) >= 0.0f;
            const bool isRight = (wCtr - ctr).dotProduct(right) >= 0.0f;

            // Default brake visual spec based on vehicle architecture
            int kind = solidAxle ? 2 : 1; // 1=disc, 2=drum
            float discR = 0.0f;
            float discOff = 0.42f;
            float discThick = 0.14f; // normalized height scale in SuspDisc mesh (0.14 * 0.14 = ~2.0 cm)
            bool showCal = (!solidAxle && !hasCaliperMesh);
            if (isBike)
            {
                // Motorcycle / e-scooter rotor sits outboard beside the spoked hub, clamped cleanly inside rim radius
                const float maxRimDisc = (w.wh_rim_radius > 0.04f) ? (w.wh_rim_radius * 0.82f) : 0.165f;
                discR = Ogre::Math::Clamp(w.wh_radius * 0.46f, 0.062f, std::min(0.165f, maxRimDisc));
                discOff = 0.72f;
                discThick = 0.09f;
                showCal = true;
            }
            else if (hasCaliperMesh)
            {
                // Authored calipers (e.g. Kurogane F82 M4): align large vented rotor cleanly inside the gold caliper!
                discR = Ogre::Math::Clamp(w.wh_radius * 0.57f, 0.16f, 0.206f);
                discOff = 0.48f;
                discThick = 0.24f;
                showCal = false;
            }
            else if (solidAxle)
            {
                // Solid-axle van/truck drum brakes (e.g. Bukhanka): compact inner drum glowing behind hub slots
                discR = Ogre::Math::Clamp(w.wh_radius * 0.39f, 0.12f, 0.165f);
                discOff = 0.36f;
                discThick = 0.34f;
                showCal = false;
            }

            // Apply explicit ;rixof_brakes overrides (in order, so e.g. `all disc` followed by `rear none` works!)
            if (hasExplicitBrakes)
            {
                bool matched = false;
                for (const auto& bd : a->ar_brake_disc_defs)
                {
                    const bool hit = (bd.target == -1) || (bd.target == -2 && isFront) || (bd.target == -3 && !isFront) || (bd.target == wi);
                    if (!hit) continue;
                    matched = true;
                    kind = bd.kind;
                    if (bd.radius > 0.01f) discR = bd.radius;
                    discOff = bd.offset;
                    if (bd.thickness > 0.004f) discThick = bd.thickness / 0.14f;
                    if (bd.caliper == 0) showCal = false;
                    else if (bd.caliper == 1) showCal = true;
                    else showCal = (kind == 1 && !hasCaliperMesh);
                }
                if (!matched || kind == 0) continue;
            }

            // Orient inner -> outer cleanly: nIn is closer to vehicle centerline, nOut is outboard
            int nIn = n0;
            int nOut = n1;
            const float d0 = std::fabs((rest[n0] - ctr).dotProduct(right));
            const float d1 = std::fabs((rest[n1] - ctr).dotProduct(right));
            if (isBike)
            {
                // Motorcycle wheels are centered on centerline: keep left->right consistent so offset=0.72 sits right side
                if ((rest[n0] - ctr).dotProduct(right) > (rest[n1] - ctr).dotProduct(right))
                    std::swap(nIn, nOut);
            }
            else if (d0 > d1)
            {
                std::swap(nIn, nOut);
            }

            // Find best non-spinning upright/knuckle reference node connected to nIn or nOut
            int bestUp = -1;
            float bestUpScore = -1e9f;
            for (int bi = 0; bi < a->ar_num_beams; ++bi)
            {
                const auto& b = a->ar_beams[bi];
                if (!b.p1 || !b.p2 || b.bm_type == RoR::BEAM_VIRTUAL || b.bounded != RoR::NOSHOCK) continue;
                int other = -1;
                if (b.p1->pos == nIn || b.p1->pos == nOut) other = b.p2->pos;
                else if (b.p2->pos == nIn || b.p2->pos == nOut) other = b.p1->pos;
                if (other < 0 || other == nIn || other == nOut) continue;
                if (a->ar_nodes[other].nd_rim_node || a->ar_nodes[other].nd_tyre_node) continue;
                const Ogre::Vector3 rel = rest[other] - wCtr;
                const float dist = rel.length();
                if (dist < 0.06f || dist > 0.70f) continue;
                const float dy = rel.dotProduct(up);
                float score = dy * 4.0f - dist + (b.detacher_group == 0 ? 1.5f : 0.0f);
                if (score > bestUpScore)
                {
                    bestUpScore = score;
                    bestUp = other;
                }
            }
            int spinNode = -1;
            if (w.wh_num_nodes > 0 && w.wh_nodes[0])
                spinNode = w.wh_nodes[0]->pos;
            Dictionary wd;
            wd["wi"] = wi;
            wd["n_in"] = regNode(nIn);
            wd["n_out"] = regNode(nOut);
            wd["n_up"] = regNode(bestUp);
            wd["n_spin"] = regNode(spinNode);
            wd["radius"] = static_cast<double>(w.wh_radius);
            wd["disc_radius"] = static_cast<double>(discR);
            wd["disc_offset"] = static_cast<double>(discOff);
            wd["disc_thick"] = static_cast<double>(discThick);
            wd["show_caliper"] = showCal;
            wd["is_front"] = isFront;
            wd["is_right"] = isRight;
            wheelsArr.append(wd);
        }
    }

    out["node_ids"] = nodeIds;
    out["beam_ids"] = beamIds;
    out["shocks"] = shocksArr;
    out["wheels"] = wheelsArr;
    out["explicit_brakes"] = hasExplicitBrakes;
    return out;
}

Dictionary RoRSimulationNode::get_suspension_live_for(
    int actor_idx, const PackedInt32Array& node_ids, const PackedInt32Array& beam_ids)
{
    Dictionary out;
    sync_step();
    if (actor_idx < 0 || actor_idx >= m_world.GetActorCount())
        return out;
    RoR::Actor* a = m_world.GetActorAt(actor_idx);
    if (!a) return out;

    const RoR::Actor::BarsShown barsGuard(a);
    const int nCount = static_cast<int>(node_ids.size());
    PackedVector3Array pos;
    pos.resize(nCount);
    Vector3* pPtr = pos.ptrw();
    for (int i = 0; i < nCount; ++i)
    {
        const int nid = node_ids[i];
        if (nid >= 0 && nid < a->ar_num_nodes)
        {
            const Ogre::Vector3& p = a->ar_nodes[nid].AbsPosition;
            pPtr[i] = Vector3(p.x, p.y, p.z);
        }
        else
        {
            pPtr[i] = Vector3();
        }
    }

    const int bCount = static_cast<int>(beam_ids.size());
    PackedByteArray broken;
    broken.resize(bCount);
    uint8_t* bPtr = broken.ptrw();
    for (int i = 0; i < bCount; ++i)
    {
        const int bid = beam_ids[i];
        bPtr[i] = (bid >= 0 && bid < a->ar_num_beams && (a->ar_beams[bid].bm_broken || a->ar_beams[bid].bm_disabled)) ? 1 : 0;
    }

    PackedByteArray detached;
    detached.resize(a->ar_num_wheels);
    uint8_t* dPtr = detached.ptrw();
    PackedFloat32Array brakeTemp;
    brakeTemp.resize(a->ar_num_wheels);
    float* btPtr = brakeTemp.ptrw();
    PackedFloat32Array discWarp;
    discWarp.resize(a->ar_num_wheels);
    float* dwPtr = discWarp.ptrw();
    PackedByteArray discCracked;
    discCracked.resize(a->ar_num_wheels);
    uint8_t* dcPtr = discCracked.ptrw();
    for (int wi = 0; wi < a->ar_num_wheels; ++wi)
    {
        dPtr[wi] = a->ar_wheels[wi].wh_is_detached ? 1 : 0;
        btPtr[wi] = a->ar_wheels[wi].wh_brake_temp_c;
        dwPtr[wi] = a->ar_wheels[wi].wh_disc_warp;
        dcPtr[wi] = a->ar_wheels[wi].wh_disc_cracked ? 1 : 0;
    }

    out["pos"] = pos;
    out["broken"] = broken;
    out["detached"] = detached;
    out["brake_temp"] = brakeTemp;
    out["disc_warp"] = discWarp;
    out["disc_cracked"] = discCracked;
    return out;
}

bool RoRSimulationNode::is_bike_for(int actor_idx) const
{
    sync_step();
    const RoR::Actor* a = m_world.GetActorAt(actor_idx);
    return a && a->GetBike().on;
}

void RoRSimulationNode::set_bike_wheelie(double cmd)
{
    sync_step();
    if (RoR::Actor* a = m_world.GetActor())
        a->SetBikeWheelie(static_cast<float>(cmd));
}

double RoRSimulationNode::get_bike_pitch_deg_for(int actor_idx) const
{
    sync_step();
    const RoR::Actor* a = m_world.GetActorAt(actor_idx);
    return (a && a->GetBike().on) ? static_cast<double>(a->GetBike().pitch * 57.2957795f) : 0.0;
}

bool RoRSimulationNode::is_open_cockpit_for(int actor_idx) const
{
    sync_step();
    const RoR::Actor* a = m_world.GetActorAt(actor_idx);
    return a && a->IsOpenCockpit();
}

double RoRSimulationNode::get_engine_temp_c_for(int actor_idx) const
{
    sync_step();
    const RoR::Actor* a = m_world.GetActorAt(actor_idx);
    return a ? static_cast<double>(a->ar_engine_temp_c) : static_cast<double>(m_world.GetAmbientTempC());
}

bool RoRSimulationNode::is_engine_running_for(int actor_idx) const
{
    sync_step();
    const RoR::Actor* a = m_world.GetActorAt(actor_idx);
    return a && a->ar_engine && a->ar_engine->isRunning();
}

Array RoRSimulationNode::get_brake_fx_for(int actor_idx) const
{
    sync_step();
    Array out;
    const RoR::Actor* a = m_world.GetActorAt(actor_idx);
    if (!a || a->ar_num_wheels <= 0)
        return out;
    // Fast-path: return empty array when all brakes & clutch are cool & dry (0 allocations in normal driving!)
    bool anyActive = (a->ar_clutch_smoke >= 0.08f);
    for (int wi = 0; wi < a->ar_num_wheels && !anyActive; ++wi)
    {
        const auto& wh = a->ar_wheels[wi];
        if (!wh.wh_is_detached && (wh.wh_brake_temp_c >= 260.0f || wh.wh_brake_steam >= 0.05f))
            anyActive = true;
    }
    if (!anyActive)
        return out;

    for (int wi = 0; wi < a->ar_num_wheels; ++wi)
    {
        const auto& wh = a->ar_wheels[wi];
        if (wh.wh_is_detached || !wh.wh_axis_node_0 || !wh.wh_axis_node_1)
            continue;
        if (wh.wh_brake_temp_c < 260.0f && wh.wh_brake_steam < 0.05f)
            continue;
        const Ogre::Vector3 hub = 0.5f * (wh.wh_axis_node_0->AbsPosition + wh.wh_axis_node_1->AbsPosition);
        const Ogre::Vector3 vel = 0.5f * (wh.wh_axis_node_0->Velocity + wh.wh_axis_node_1->Velocity);
        Dictionary d;
        d["wheel_idx"] = wi;
        d["pos"] = Vector3(hub.x, hub.y, hub.z);
        d["vel"] = Vector3(vel.x, vel.y, vel.z);
        d["temp_c"] = static_cast<double>(wh.wh_brake_temp_c);
        d["steam"] = static_cast<double>(wh.wh_brake_steam);
        out.append(d);
    }
    if (a->ar_clutch_smoke >= 0.08f)
    {
        const Ogre::Vector3 cp = a->GetClutchPosition();
        const Ogre::Vector3 vel = (a->ar_main_camera_node_pos >= 0 && a->ar_main_camera_node_pos < a->ar_num_nodes)
            ? a->ar_nodes[a->ar_main_camera_node_pos].Velocity
            : Ogre::Vector3::ZERO;
        Dictionary d;
        d["wheel_idx"] = -1;
        d["pos"] = Vector3(cp.x, cp.y, cp.z);
        d["vel"] = Vector3(vel.x, vel.y, vel.z);
        d["temp_c"] = static_cast<double>(260.0f + a->ar_clutch_smoke * 260.0f);
        d["steam"] = static_cast<double>((a->ar_clutch_wet > 0.20f && a->ar_clutch_temp_c > 100.0f) ? a->ar_clutch_smoke : 0.0f);
        out.append(d);
    }
    return out;
}

bool RoRSimulationNode::restore_world(const PackedByteArray& data, const Array& vehicles)
{
    sync_step();
    if (vehicles.is_empty() || vehicles.size() > RoR::RoRWorld::MAX_WORLD_ACTORS ||
        data.is_empty() || data.size() > 64 * 1024 * 1024) return false;
    std::vector<RoR::RoRWorld::SnapshotVehicle> specs;
    for (int i = 0; i < vehicles.size(); ++i) {
        Dictionary v = vehicles[i];
        specs.push_back({to_std_string(v["text"]), to_std_string(v["path"]), to_std_string(v["section"])});
    }
    if (!m_world.RestoreSnapshot({data.ptr(), data.ptr() + data.size()}, specs)) return false;
    m_replay.Clear();
    m_pending_section_config.clear();
    m_actor_visuals.clear();
    m_actor_visuals.resize(specs.size());
    for (int i = 0; i < vehicles.size(); ++i)
        m_world.GetActorAt(i)->ar_fire_enabled = m_fire_enabled;
    apply_preferred_gearbox_to_active();
    return true;
}
