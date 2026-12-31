/*
    This source file is part of Rigs of Rods Android Port (Godot 4 GDExtension)
    Copyright 2005-2012 Pierre-Michel Ricordel
    Copyright 2007-2012 Thomas Fischer
    Copyright 2013-2024 Petr Ohlidal

    Rigs of Rods is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License version 3, as
    published by the Free Software Foundation.
*/

#pragma once

#include <godot_cpp/classes/image.hpp>
#include <godot_cpp/classes/array_mesh.hpp>
#include <godot_cpp/classes/mesh_instance3d.hpp>
#include <godot_cpp/classes/node3d.hpp>
#include <godot_cpp/variant/array.hpp>
#include <godot_cpp/variant/dictionary.hpp>
#include <godot_cpp/variant/packed_byte_array.hpp>
#include <godot_cpp/variant/packed_color_array.hpp>
#include <godot_cpp/variant/packed_float32_array.hpp>
#include <godot_cpp/variant/packed_int32_array.hpp>
#include <godot_cpp/variant/packed_vector2_array.hpp>
#include <godot_cpp/variant/packed_vector3_array.hpp>
#include <godot_cpp/variant/quaternion.hpp>
#include <godot_cpp/variant/string.hpp>
#include <godot_cpp/variant/transform3d.hpp>
#include <godot_cpp/variant/vector3.hpp>

#include "../core/LicensePlate.h"
#include "../core/RoRWorld.h"
#include "../core/VehicleReplay.h"

#include <array>
#include <atomic>
#include <condition_variable>
#include <mutex>
#include <thread>

namespace godot {

class RoRSimulationNode : public Node3D
{
    GDCLASS(RoRSimulationNode, Node3D)

protected:
    static void _bind_methods();

public:
    RoRSimulationNode() = default;
    ~RoRSimulationNode() override;

    // Pipelined stepping: step_simulation_async() runs one StepFrame on a worker thread so it overlaps
    // rendering; every other method waits for it first (sync_step), so callers never see a half step.
    void step_simulation_async(double delta);
    void sync_step() const;
    bool is_step_running() const;

    // Lifecycle & asset loading
    bool init_world(const String& ground_models_cfg, const String& torque_models_cfg, const String& inertia_models_cfg);
    void load_thermal_config(const String& thermal_cfg);
    bool load_proving_ground();
    bool load_custom_terrain(
        double world_size_x,
        double world_size_y,
        double world_size_z,
        const Vector3& start_pos,
        double gravity,
        int hm_width,
        int hm_height,
        const PackedFloat32Array& hm_heights);
    bool load_custom_terrain_r16(
        double world_size_x,
        double world_size_y,
        double world_size_z,
        const Vector3& start_pos,
        double gravity,
        int hm_width,
        int hm_height,
        const PackedByteArray& raw16_bytes);
    void set_winter_mode(bool enabled);
    void set_weather(double rain, double snow, double wet, double puddles, double ice, const godot::Vector3& wind);
    void set_ambient_temp_c(double temp_c);
    double get_ambient_temp_c() const;
    void cool_engine_to_ambient();
    bool shut_off_air_intake();
    void set_radio_load_for(int actor_idx, bool active);
    int pop_cold_start_event();
    void set_weather_noise(const godot::Ref<godot::Image>& image);
    double get_weather_patch(double x, double z, double amount);
    double get_open_sky_for(int actor_idx);
    bool update_cover(const godot::Vector3& center, int budget);
    godot::Ref<godot::Image> get_cover_image();
    void reset_cover();
    void set_snow_depth(double depth);
    void set_tyre_kind(int64_t kind);
    Dictionary get_tyre_info() const;
    int64_t get_snow_revision() const;
    PackedFloat32Array get_snow_base_info() const;
    Ref<Image> get_snow_base_image() const;
    PackedByteArray capture_snow() const;
    bool validate_snow(const PackedByteArray& data) const;
    bool restore_snow(const PackedByteArray& data);
    Ref<Image> get_snow_window(double origin_x, double origin_z, int64_t n, double base_y, double seconds) const;
    int64_t get_dirt_revision_for(int actor_idx) const;
    Dictionary get_dirt_for(int actor_idx) const;
    Transform3D get_dirt_pose_for(int actor_idx) const;
    double get_splash_for(int actor_idx) const;
    void end_replay_view();

    // Snowmen, see SnowmanBindings.cpp
    void set_snowman_kinds(const Array& kinds);
    Array get_snowman_surfaces() const;
    int add_snowman(int kind, const Vector3& at, double yaw, double size, int64_t seed, int tag);
    bool remove_snowman(int id);
    void clear_snowmen();
    PackedInt32Array get_snowman_revisions() const;
    Dictionary get_snowman(int id) const;
    PackedFloat32Array pose_snowman(int id, const RID& skeleton, const Vector3& origin) const;
    Array take_snow_bursts();
    void knock_snowman(int id, const Vector3& at, const Vector3& impulse);
    double get_snowman_ground(const Vector3& at) const;
    bool is_snowman_near(const Vector3& at, double room) const;
    void set_warmth(double warmth);
    PackedByteArray save_snowmen() const;
    bool restore_snowmen(const PackedByteArray& data);
    double get_snow_push(int actor_idx) const;
    void set_mud(const PackedFloat32Array& zones);
    void set_mud_map(double origin_x, double origin_z, double cell, int64_t nx, int64_t nz, const PackedByteArray& depth, double deepest, double water);
    int64_t get_mud_revision() const;
    PackedFloat32Array get_mud_info() const;
    Ref<Image> get_mud_ground(double origin_x, double origin_z, int64_t nx, int64_t nz) const;
    Ref<Image> get_mud_left(double origin_x, double origin_z, int64_t nx, int64_t nz, double seconds) const;
    double get_mud_height_at(double x, double z) const;
    PackedByteArray capture_mud() const;
    bool validate_mud(const PackedByteArray& data) const;
    bool restore_mud(const PackedByteArray& data);
    PackedFloat32Array get_wheel_mud_for(int actor_idx) const;
    Dictionary get_windscreen_info_for(int actor_idx) const;
    PackedFloat32Array get_windscreen_state_for(int actor_idx) const;
    godot::Ref<godot::Image> get_windscreen_image_for(int actor_idx) const;
    godot::PackedVector3Array get_wiper_poses_for(int actor_idx) const;
    PackedFloat32Array get_rear_windscreen_state_for(int actor_idx) const;
    godot::Ref<godot::Image> get_rear_windscreen_image_for(int actor_idx) const;
    godot::PackedVector3Array get_rear_wiper_poses_for(int actor_idx) const;
    godot::PackedVector3Array get_washer_jets_for(int actor_idx) const;
    void set_wipers_for(int actor_idx, int mode);
    void wash_windscreen_for(int actor_idx, double seconds);
    void wash_vehicle_for(int actor_idx, double seconds);
    bool is_washed_for(int actor_idx) const;
    Dictionary get_cabin_for(int actor_idx) const;
    // BodyShellBindings.cpp
    void build_shell_for(int actor_idx, const PackedInt32Array& absent);
    PackedFloat32Array stop_at_vehicles(const PackedFloat32Array& thrown) const;
    PackedFloat32Array get_reach_for(int actor_idx, const PackedVector3Array& points, const PackedVector3Array& normals) const;
    bool is_winter_mode() const;
    String get_ground_model_name_at(double x, double z) const;
    void set_terrain_ground_map(
        int map_w,
        int map_h,
        const PackedByteArray& map_bytes,
        const PackedStringArray& palette);
    void   set_water_level(bool enabled, double water_line);
    bool   has_water() const;
    double get_water_level() const;
    int  add_terrain_collision_mesh(
        const PackedByteArray& rormesh_bytes,
        const Vector3& pos,
        const Vector3& rot_deg,
        const Vector3& scale,
        bool mode_standard,
        const String& ground_model_name);
    int  add_terrain_collision_box(
        const Vector3& pos,
        const Vector3& rot_deg,
        const Vector3& lo,
        const Vector3& hi,
        const Vector3& box_rot_deg,
        bool is_rotating,
        bool is_virtual,
        const Vector3& scale,
        const String& ground_model_name);
    Ref<ArrayMesh> build_static_rormesh(const PackedByteArray& rormesh_bytes);
    Dictionary     build_static_rormesh_info(const PackedByteArray& rormesh_bytes);
    Array          build_spatial_super_batches(const Array& entries, double cell_size = 300.0);
    PackedByteArray convert_ogre_mesh_bytes(const PackedByteArray& ogre_mesh_bytes, bool preserve_submeshes = true);
    bool load_vehicle_from_text(const String& truck_text, const String& filename, const Vector3& spawn_offset = Vector3());
    int  spawn_additional_vehicle(const String& truck_text, const String& filename);
    int  spawn_additional_vehicle_at(const String& truck_text, const String& filename, const Vector3& pos, double yaw_rad);
    int  spawn_remote_vehicle_at(const String& truck_text, const String& filename, const Vector3& pos, double yaw_rad);
    // AI traffic: kinematic rigid cars that wake into soft bodies when something hits them.
    int  spawn_traffic_vehicle_at(const String& truck_text, const String& filename, const Vector3& pos, double yaw_rad);
    bool traffic_capture_shape(int actor_idx);
    Dictionary traffic_shape_info(int actor_idx) const;
    bool traffic_set_kinematic(int actor_idx, bool kinematic);
    void traffic_set_ghost(int actor_idx, bool ghost);
    bool is_actor_traffic(int actor_idx) const;
    bool is_traffic_kinematic(int actor_idx) const;
    PackedFloat32Array traffic_drive_batch(const PackedFloat32Array& data, double dt);
    Array traffic_scan_roads(const Vector3& center, double radius, double cell, bool include_tracks) const;
    /// Frozen = flexbody / mesh skinning skipped for this actor (the game moves the slot root
    /// rigidly instead): far kinematic traffic cars.
    void set_actor_visual_frozen(int actor_idx, bool frozen);
    void traffic_controls(int actor_idx, double throttle, double brake, double steer);
    bool ai_take(int actor_idx, bool engine);
    void ai_park(int actor_idx);
    void ai_drive(int actor_idx, double throttle, double brake, double steer, int gear);
    Dictionary get_ai_sense_for(int actor_idx) const;
    PackedFloat32Array ai_probe(int actor_idx, const PackedFloat32Array& headings, double distance, int ignore_idx) const;
    bool traffic_restore(int actor_idx, const Vector3& pos, double yaw_rad);
    PackedInt32Array pop_traffic_wake_events();
    bool replace_active_vehicle(const String& truck_text, const String& filename);
    bool replace_vehicle_at_from_text(int actor_idx, const String& truck_text, const String& filename);
    // Section configs (sectionconfig/section) + loader compatibility report
    PackedStringArray get_section_configs(const String& truck_text) const;
    void       set_pending_section_config(const String& name);
    String     get_pending_section_config() const;
    String     get_active_section_config(int actor_idx) const;
    Dictionary analyze_vehicle_text(const String& truck_text, const String& truck_path, const String& section_config = "") const;
    Dictionary get_vehicle_compatibility(int actor_idx) const;
    bool remove_active_vehicle();
    bool remove_vehicle_at(int actor_idx);
    bool set_actor_networked(int actor_idx, bool networked);
    bool is_actor_networked(int actor_idx) const;
    bool can_enter_vehicle(int actor_idx) const;
    void set_actor_tyre_load_sensitivity(int actor_idx, bool enabled);
    bool get_actor_tyre_load_sensitivity(int actor_idx) const;
    void set_actor_ror_tyres(int actor_idx, bool enabled);
    bool get_actor_ror_tyres(int actor_idx) const;
    void toggle_traction_control();
    void toggle_anti_lock_brake();
    bool is_actor_network_proxy(int actor_idx) const;
    bool is_actor_net_paused(int actor_idx) const;
    Dictionary get_actor_net_signature(int actor_idx) const;
    PackedByteArray pack_actor_net_state(int actor_idx, int timestamp_ms) const;
    PackedByteArray pack_actor_net_state_ex(int actor_idx, int timestamp_ms, bool compact, bool paused) const;
    bool push_actor_net_state(int actor_idx, const PackedByteArray& data, double local_now_ms);
    void update_network_actors(double local_now_ms);
    Array pop_pending_net_impacts();
    bool apply_remote_impact(int actor_idx, const Vector3& world_pos, const Vector3& impulse, double impact_speed, double attacker_mass);
    int  get_vehicle_count() const;
    int  get_active_vehicle_index() const;
    bool set_active_vehicle(int idx);
    int  switch_next_vehicle();
    void reset_vehicle();
    void disassemble_vehicle();
    void explode_vehicle();
    double get_terrain_height_at(double x, double z) const;
    double get_surface_height_at(double x, double z, double max_y = 1000.0) const;
    bool set_vehicle_spawn_point(const Vector3& pos, double yaw_rad);
    bool teleport_active_vehicle(const Vector3& pos, double yaw_rad, bool reset_damage = false);
    bool move_active_vehicle(const Vector3& delta_pos, double delta_yaw_rad, bool level_upright = false);

    // Fixed-step physics simulation (2000 Hz PHYSICS_DT = 0.0005s)
    void step_simulation(double delta);
    void set_replay_recording(bool enabled);
    void set_replay_length(double seconds);
    Dictionary get_replay_info() const;
    Dictionary render_replay(double seconds, const Array& slots, int focus, int cockpit = 0);
    void step_exact_substeps(int num_steps);

    // Geometry generation from live soft-body state
    Ref<ArrayMesh> build_terrain_mesh();
    Rect2 get_terrain_world_rect() const;
    Ref<Image> render_minimap_image(int64_t size_px) const;
    Array build_terrain_chunks(int grid_div = 6);
    Array get_obstacle_boxes() const;
    void update_vehicle_meshes(MeshInstance3D* body_mesh_inst, MeshInstance3D* wheel_mesh_inst, MeshInstance3D* beam_mesh_inst);
    void update_vehicle_meshes_for(int actor_idx, MeshInstance3D* body_mesh_inst, MeshInstance3D* wheel_mesh_inst, MeshInstance3D* beam_mesh_inst);

    // FlexBody, MeshWheel, Prop & ManagedMaterials API
    void load_flexbody_meshes(const Dictionary& mesh_buffers);
    void load_flexbody_meshes_for(int actor_idx, const Dictionary& mesh_buffers);
    bool has_flexbodies() const;
    bool has_flexbodies_for(int actor_idx) const;
    Array get_managed_materials() const;
    Array get_managed_materials_for(int actor_idx) const;
    Array get_flexbody_infos() const;
    Array get_flexbody_infos_for(int actor_idx) const;
    Array get_wheel_rim_infos() const;
    Array get_wheel_rim_infos_for(int actor_idx) const;
    Dictionary get_loaded_mesh_for(int actor_idx, const String& mesh_name) const;
    Array get_prop_infos() const;
    Array get_prop_infos_for(int actor_idx) const;
    void update_flexbody_visuals(const Array& flex_instances, const Array& tire_instances, const Array& rim_instances, const Array& prop_instances);
    void update_flexbody_visuals_for(int actor_idx, const Array& flex_instances, const Array& tire_instances, const Array& rim_instances, const Array& prop_instances);
    void prepare_all_flexbodies_parallel(const Array& slots, Vector3 eye, double angular_tolerance);

    // Driving & simulation controls
    void set_throttle(double value);
    void set_brake(double value);
    void set_steering(double value, int source = 0);
    void set_steering_sensitivity(double value);
    void set_reverse(bool reverse);
    void toggle_reverse();
    void set_parking_brake(bool engaged);
    void toggle_parking_brake();
    Dictionary get_drivetrain_state() const;
    void toggle_transfer_mode();
    void toggle_transfer_range();
    void cycle_differentials(bool between_axles);
    bool is_parking_brake_on() const;
    void set_clutch(double value);
    double get_clutch() const;
    void shift_up();
    void shift_down();
    void set_gearbox_mode(int mode);
    int  get_gearbox_mode() const;
    void toggle_gearbox_mode();
    void set_paused(bool paused);
    bool is_paused() const;
    void set_beam_overlay_mode(int mode);
    int  get_beam_overlay_mode() const;
    void set_headlights(bool on);
    void toggle_headlights();
    bool get_headlights_on() const;
    void set_headlight_mode(int mode);
    void set_headlight_mode_for(int actor_idx, int mode);
    void cycle_headlight_mode();
    int  get_headlight_mode() const;
    void set_fog_lights(bool on);
    void toggle_fog_lights();
    bool get_fog_lights_on() const;
    void set_beacons(bool on);
    void toggle_beacons();
    bool get_beacons_on() const;
    void set_engine_running(bool on);
    void stop_engine_keep_power();
    void toggle_engine();
    bool is_engine_running() const;
    void set_ignition_contact(bool on);
    bool has_ignition_contact() const;
    void set_starter(bool on);
    bool is_starter_active() const;
    void set_blinker_mode(int mode);
    void toggle_blinker_mode(int mode);
    int  get_blinker_mode() const;
    bool get_blinker_phase() const;

    // Authentic RoR vehicle commands (doors, hood, trunk, crane booms, hydraulics)
    Array get_vehicle_commands() const;
    Dictionary get_mechanism_probe_info() const;
    Dictionary measure_command_key(int cmd_key, double seconds, bool key_joints_only = false);
    void set_command_key(int cmd_key, double val);
    void toggle_command_pair(int short_key, int long_key);

    // Live Configurator Tuning, Interactive Walk-Mode Panels & Walker Collision
    void set_vehicle_tuning(double power_mul, double grip_mul, double susp_stiff_mul, double ride_height_m);
    void set_vehicle_handling(const Dictionary& values);
    Dictionary get_vehicle_tuning() const;
    void set_vehicle_suspension(const Dictionary& values);
    Dictionary get_vehicle_suspension();
    void set_vehicle_air_suspension(bool enabled, const PackedFloat32Array& targets_4 = PackedFloat32Array());
    Dictionary get_vehicle_air_suspension();
    PackedFloat32Array get_wheel_travel() const;
    void bounce_vehicle(double speed);
    Array get_interactive_parts_for(int actor_idx) const;
    bool toggle_interactive_part(int actor_idx, const String& part_id);
    void set_panel_open_mask_for(int actor_idx, int mask);
    int get_panel_open_mask_for(int actor_idx) const;
    double get_door_open_fraction_for(int actor_idx, bool include_windows = true) const;
    int get_dash_lamps_for(int actor_idx) const;
    double clear_view_distance(const Vector3& from, const Vector3& dir, double max_dist, double radius) const;
    Vector3 find_vehicle_exit_position(int actor_idx, double preferred_side_offset = 1.85) const;
    Dictionary step_walker(const Vector3& pos, const Vector3& vel, const Vector3& move_dir, bool jump_req, double dt);

    // Inter-vehicle couplers (5th wheel, rear hitch, drawbar, road-train)
    Array get_coupler_infos() const;
    bool toggle_coupler(int actor_idx, int coupler_idx);
    int arm_or_lock_all_couplers();
    int unlock_all_couplers();
    bool has_engine() const;
    Dictionary get_flare_material_types(int actor_idx) const;
    Dictionary get_light_state_for(int actor_idx) const;

    // Node Grabber, Tow Ropes, Cargo Ties, Lockgroups, Exhausts, Sparks, SoundSources, Cruise, TyrePressure, Live Repair
    Dictionary pick_nearest_node(const Vector3& ray_origin, const Vector3& ray_dir, double max_dist = 45.0) const;
    PackedVector3Array get_grabbable_nodes_for(int actor_idx) const;
    bool set_node_grab(int actor_idx, int node_idx, const Vector3& target_pos, double strength = 1.0);
    void clear_node_grab();
    Dictionary get_node_grab_info() const;
    int add_world_pin_tether(int actor_idx, int node_idx, const Vector3& anchor_pos);
    int add_vehicle_tether(int actor_a, int node_a, int actor_b, int node_b, double custom_rest_len = -1.0, int kind = 0);
    bool adjust_tether_length(int tether_id, double delta_m);
    bool remove_tether(int tether_id);
    int toggle_ties(int group = -1);
    Dictionary get_tie_status() const;
    Dictionary get_tie_status_for(int actor_idx) const;
    int toggle_ties_for(int actor_idx, int group);
    PackedInt32Array get_coupled_actors(int actor_idx) const;
    int get_pair_skipped_triangles(int owner_idx, int other_idx) const;
    int toggle_lockgroups(int group = -1);
    int toggle_quick_tow_rope();
    Dictionary get_tow_anchor_infos() const;
    int toggle_hooks(int group = -1);
    Array get_hook_infos() const;
    Array get_active_rope_cables() const;
    Array get_active_tethers() const;
    Array get_exhaust_emitters_for(int actor_idx) const;
    // .truck 'particles': [{pos, dir, system, active}] per emitter; toggled by the player (upstream 'G').
    Array get_custom_particle_emitters_for(int actor_idx) const;
    void toggle_custom_particles();
    bool are_custom_particles_active() const;
    bool has_custom_particles() const;
    Dictionary get_radiator_steam_for(int actor_idx) const;
    Array get_brake_fx_for(int actor_idx) const;
    bool is_bike_for(int actor_idx) const;
    void set_bike_wheelie(double cmd);
    double get_bike_pitch_deg_for(int actor_idx) const;
    bool is_open_cockpit_for(int actor_idx) const;
    double get_engine_temp_c_for(int actor_idx) const;
    bool is_engine_running_for(int actor_idx) const;
    Array get_fluid_leaks_for(int actor_idx) const;
    double get_engine_damage() const;
    double get_radiator_damage() const;
    double get_engine_temp_c() const;
    double get_fuel_level() const;
    double get_oil_level() const;
    double get_coolant_level() const;
    bool is_oil_pressure_low() const;
    bool is_engine_seized() const;
    bool is_engine_destroyed() const;
    bool pop_engine_seize_event();
    int pop_flood_event();
    int pop_brake_fail_event();
    int pop_clutch_event();
    int pop_battery_event();
    int pop_oil_event();
    bool trigger_vehicle_fault(const String& fault_id);
    Dictionary get_flood_state_for(int actor_idx) const;
    void set_fire_enabled(bool enabled);
    bool is_fire_enabled() const;
    Dictionary get_fire_state_for(int actor_idx) const;
    Array drain_explosion_events();
    void ignite_active_vehicle();
    Array drain_spark_events();
    Array get_sound_sources_for(int actor_idx) const;
    void set_tyre_pressure(double psi);
    void set_wheel_tyre_pressure(int wheel_idx, double psi);
    Array get_wheel_pressure_info() const;
    void adjust_tyre_pressure(double delta_psi);
    double get_tyre_pressure() const;
    void toggle_cruise_control();
    void set_cruise_control(bool enabled, double target_kmh = -1.0);
    void adjust_cruise_speed(double delta_kmh);
    Dictionary get_cruise_control_state() const;
    bool puncture_wheel(int wheel_idx = -1);
    bool shred_wheel(int wheel_idx = -1);
    void repair_tyres();
    Array get_wheel_states() const;
    Array get_wheel_states_for(int actor_idx) const;
    void refuel_vehicle(double amount_frac = 1.0);
    bool set_trailer_legs(int actor_idx, bool extended);
    bool toggle_trailer_legs(int actor_idx);
    bool repair_active_vehicle_step(double dt_sec);
    Dictionary get_actor_audio_state_for(int actor_idx) const;
    Array get_videocameras_for(int actor_idx) const;
    Dictionary get_cabin_mount_for(int actor_idx, const Vector3& offset) const;
    /// Parking sensors: metres to the nearest obstacle for 4 front and 4 rear sensors (each left to right), -1 = clear.
    PackedFloat32Array get_parking_distances_for(int actor_idx, double range) const;
    /// Fits a number plate; the instance that shows it stands in prop_instances with the meta "plate_end" (0 front, 1 rear).
    Dictionary place_plate_for(int actor_idx, bool rear, const Dictionary& options);
    Dictionary get_plate_state_for(int actor_idx, bool rear) const;
    Dictionary raycast_flexbodies_for(int actor_idx, const Vector3& from, const Vector3& dir, double max_dist, const PackedInt32Array& skip) const;

    // Crash-Test Dummies (Rotation-Invariant Seated Dynamics + Solid Car Collision Ragdoll & 6-DOF Head-Cam)
    Dictionary get_occupants_for(int actor_idx) const;
    void set_gear_lever_for(int actor_idx, const Vector4& pose);
    void set_exhaust_points_for(int actor_idx, const PackedVector3Array& points);
    PackedFloat32Array get_command_values_for(int actor_idx, const PackedInt32Array& keys) const;
    bool set_dummy_body(int dummy_id, double scale, double recline_deg, const Vector3& seat_shift);
    bool set_dummy_gear(int dummy_id, const PackedFloat32Array& blow, const PackedFloat32Array& jolt, int key);
    Array get_vehicle_seats_for(int actor_idx) const;
    int spawn_dummy(int actor_idx, int seat_slot, bool stay_in_cabin = true);
    bool remove_dummy(int dummy_id);
    void clear_dummies_for(int actor_idx);
    bool set_dummy_stay_in_cabin(int dummy_id, bool stay_in_cabin);
    void set_vehicle_dummies_stay_in_cabin(int actor_idx, bool stay_in_cabin);
    bool set_dummy_seat_offset(int dummy_id, const Vector3& local_offset);
    void reset_dummies_for(int actor_idx);
    Array get_dummy_states() const;
    Array get_airbag_states() const;

    // Telemetry getters
    String  get_vehicle_name() const;
    Vector3 get_vehicle_position() const;
    Vector3 get_vehicle_position_for(int actor_idx) const;
    Vector3 get_vehicle_velocity() const;
    Vector3 get_vehicle_direction_for(int actor_idx) const;
    Vector3 get_vehicle_half_extents_for(int actor_idx) const;
    Vector3 get_vehicle_direction() const;
    Vector3 get_vehicle_up() const;
    Dictionary get_first_person_camera(int index = 0) const;
    Dictionary first_person_camera(const RoR::Actor* a, int index) const;
    int get_cockpit_camera_count() const;
    PackedVector3Array get_camera_rail() const;
    Vector3 get_orbit_center() const;
    PackedByteArray capture_world(int count);
    bool restore_world(const PackedByteArray& data, const Array& vehicles);
    int get_last_flex_reskin_count() const { const auto* a = m_world.GetActor(); return a ? a->GetLastFlexReskinCount() : 0; }
    int get_total_flexbody_count() const { const auto* a = m_world.GetActor(); return a ? a->GetTotalFlexBodyCount() : 0; }
    PackedByteArray decode_audio_to_wav(const PackedByteArray& data, const String& ext, const String& temp_dir = String()) const;
    Array get_headlight_transforms() const;
    Array get_headlight_transforms_for(int actor_idx) const;
    Dictionary get_headlight_beams_for(int actor_idx) const;
    Array get_flare_states() const;
    Array get_flare_states_for(int actor_idx) const;
    Array get_lamp_emitters_for(int actor_idx) const;
    // Changes whenever any flare's quantised intensity (or the headlight mode) changes; 0 = all lamps dark.
    int64_t get_lamp_signature_for(int actor_idx) const;
    Array get_wheel_contacts_for(int actor_idx) const;
    double  get_speed_kmh() const;
    double  get_engine_rpm() const;
    double  get_engine_redline_rpm() const;
    int     get_current_gear() const;
    String  get_gear_string() const;
    int     get_node_count() const;
    int     get_beam_count() const;
    int     get_deformed_beam_count() const;
    int     get_broken_beam_count() const;
    int     get_wheel_count() const;
    int     get_wheel_count_for(int actor_idx) const;
    String  get_cab_material_for(int actor_idx) const;
    int     get_active_ground_contacts() const;
    double  get_total_mass_kg() const;
    double  get_physics_step_time_ms() const;
    double  get_substep_time_us() const;
    int     get_last_substep_count() const;
    Dictionary get_telemetry_dict() const;
    Dictionary get_chassis_telemetry_for(int actor_idx) const;
    Dictionary get_suspension_rig_for(int actor_idx) const;
    Dictionary get_suspension_live_for(int actor_idx, const PackedInt32Array& node_ids, const PackedInt32Array& beam_ids);
    Dictionary get_damage_zones() const;

private:
    std::string m_pending_section_config; // consumed by the next load/spawn/replace call
    void consume_pending_section_config();
    struct DynamicMeshSlot
    {
        Ref<ArrayMesh> mesh;
        AABB bounds;
        PackedByteArray vertex_buf;
        PackedByteArray attr_buf;
        std::vector<float> last_damage;
        std::vector<float> last_scrape;
        int64_t vertex_count = 0;
        int64_t index_count = 0;
        uint32_t vstride = 0;
        uint32_t nstride = 0;
        uint32_t astride = 0;
        uint32_t off_n = 0;
        uint32_t off_c = 0;
        uint64_t last_revision = 0;
        bool replay_paint = false;
        uint64_t paint_revision = 0;
        uint64_t last_index_revision = 0;
        bool initialized = false;
    };

    static Ref<ArrayMesh> build_triangle_mesh_from_vertices(const std::vector<RoR::RenderVertex>& verts, Ref<ArrayMesh> reuse_mesh);
    static Ref<ArrayMesh> build_line_mesh_from_vertices(const std::vector<RoR::RenderLineVertex>& verts, Ref<ArrayMesh> reuse_mesh);
    static Ref<ArrayMesh> build_indexed_mesh(
        const std::vector<Ogre::Vector3>& positions,
        const std::vector<Ogre::Vector3>& normals,
        const std::vector<Ogre::Vector2>& uvs,
        const std::vector<Ogre::Vector2>* uvs2,
        const std::vector<float>* damage_alphas,
        const std::vector<uint32_t>& indices,
        Ref<ArrayMesh> reuse_mesh,
        uint64_t surface_flags = 0,
        const std::vector<float>* scrape_alphas = nullptr,
        const std::vector<Ogre::Vector2>* scrape_dirs = nullptr,
        const std::vector<uint8_t>* shelter = nullptr);
    static Ref<ArrayMesh> build_multi_surface_mesh(const std::vector<RoR::RawMeshData>& submeshes);
    static void update_dynamic_mesh(
        DynamicMeshSlot& slot,
        const std::vector<Ogre::Vector3>& positions,
        const std::vector<Ogre::Vector3>& normals,
        const std::vector<Ogre::Vector2>& uvs,
        const std::vector<float>* damage_alphas,
        const std::vector<uint32_t>& indices,
        const std::vector<Ogre::Vector2>* uvs2 = nullptr,
        const std::vector<float>* scrape_alphas = nullptr,
        const std::vector<Ogre::Vector2>* scrape_dirs = nullptr,
        MeshInstance3D* target_mi = nullptr,
        const std::vector<uint8_t>* shelter = nullptr);

    const RoR::VehicleReplay::Looks* m_replay_looks = nullptr;
    const RoR::VehicleReplay::Cursor* m_replay_cursor = nullptr;     // while render_replay() draws
    // What the vehicles looked like at the moment the replay shows. The getters of lamps and dirt answer from here until
    // end_replay_view(), so the game draws both the same way.
    struct ReplayView {
        bool shown = false, washed = false;
        Dictionary light, dirt;
        Dictionary headlights;
        Array emitters, flares, videocameras, airbags;
        Transform3D dirt_pose;
        Dictionary cabin;
        godot::PackedVector3Array wipers, jets;
        std::shared_ptr<const RoR::Windscreen> glass;
        Vector3 position;
        int64_t lamp_signature = 0, dirt_id = 0;
        int dash_lamps = 0;
    };
    std::vector<ReplayView> m_replay_views;
    bool m_replay_shown = false;
    struct SnowmanMoment { std::shared_ptr<const RoR::Snowmen::Picture> left, right; };
    std::vector<SnowmanMoment> m_replay_snowmen;
    float m_replay_fraction = 0.f;
    const SnowmanMoment* snowman_moment(int id, SnowmanMoment& live) const;
    const ReplayView* replay_view(int actor_idx) const;

    struct ActorVisualCache
    {
        bool visual_frozen = false;
        Ref<ArrayMesh> body_mesh;
        Ref<ArrayMesh> wheel_mesh;
        Ref<ArrayMesh> beam_mesh;
        std::vector<DynamicMeshSlot> flex_meshes;
        std::array<RoR::LicensePlate, 2> plates;      // front, rear: see place_plate_for()
        std::array<DynamicMeshSlot, 2> plate_meshes;
        std::array<bool, 2> plate_loose{};             // which shape the mesh has: on the car or knocked off
        std::vector<DynamicMeshSlot> tire_meshes;
        uint32_t idle_skip_counter = 0;
        int last_broken_count = -1;
        bool flex_preskinned = false;
    };

    void step_worker_loop();
    mutable std::mutex m_step_mutex;
    mutable std::condition_variable m_step_cv;
    std::thread m_step_thread;
    mutable double m_wait_ms = 0.0;
    std::atomic<bool> m_step_busy{false};
    bool m_step_pending = false;
    bool m_step_quit = false;
    double m_step_dt = 0.0;

    void run_frame(double delta);
    RoR::VehicleReplay m_replay;
    static constexpr int COVER_N = 64;              // cells each way, a power of two
    static constexpr float COVER_CELL = 0.75f;      // m
    std::vector<std::pair<int, int>> m_cover_at;    // which cell of the world each one holds
    godot::PackedByteArray m_cover_height;          // floats
    std::pair<int, int> m_cover_center{ INT32_MIN, 0 };
    bool m_cover_done = false;
    bool m_record_replay = false;
    RoR::RoRWorld m_world;
    RoR::BeamOverlayMode m_beam_overlay_mode = RoR::BeamOverlayMode::ALL_STRESS;
    bool m_world_initialized = false;
    bool m_fire_enabled = true;
    int  m_preferred_gearbox_mode = 0; // 0=AUTO, 1=SEMI_AUTO, 2=MANUAL (kept across reloads/switches/restores)
    void apply_preferred_gearbox_to_active();

    std::vector<RoR::RenderVertex> m_scratch_body_verts;
    std::vector<RoR::RenderVertex> m_scratch_wheel_verts;
    std::vector<RoR::RenderLineVertex> m_scratch_beam_verts;

    std::vector<ActorVisualCache> m_actor_visuals;
    std::vector<RoR::FlexRenderOptions> m_flex_options;
};

} // namespace godot
