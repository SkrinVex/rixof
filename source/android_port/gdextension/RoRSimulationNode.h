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

#include <godot_cpp/classes/array_mesh.hpp>
#include <godot_cpp/classes/mesh_instance3d.hpp>
#include <godot_cpp/classes/node3d.hpp>
#include <godot_cpp/variant/array.hpp>
#include <godot_cpp/variant/dictionary.hpp>
#include <godot_cpp/variant/packed_byte_array.hpp>
#include <godot_cpp/variant/packed_color_array.hpp>
#include <godot_cpp/variant/packed_int32_array.hpp>
#include <godot_cpp/variant/packed_vector2_array.hpp>
#include <godot_cpp/variant/packed_vector3_array.hpp>
#include <godot_cpp/variant/quaternion.hpp>
#include <godot_cpp/variant/string.hpp>
#include <godot_cpp/variant/transform3d.hpp>
#include <godot_cpp/variant/vector3.hpp>

#include "../core/RoRWorld.h"

namespace godot {

class RoRSimulationNode : public Node3D
{
    GDCLASS(RoRSimulationNode, Node3D)

protected:
    static void _bind_methods();

public:
    RoRSimulationNode() = default;
    ~RoRSimulationNode() override = default;

    // Lifecycle & asset loading
    bool init_world(const String& ground_models_cfg, const String& torque_models_cfg, const String& inertia_models_cfg);
    bool load_vehicle_from_text(const String& truck_text, const String& filename, const Vector3& spawn_offset = Vector3());
    void reset_vehicle();

    // Fixed-step physics simulation (2000 Hz PHYSICS_DT = 0.0005s)
    void step_simulation(double delta);
    void step_exact_substeps(int num_steps);

    // Geometry generation from live soft-body state
    Ref<ArrayMesh> build_terrain_mesh();
    Array get_obstacle_boxes() const;
    void update_vehicle_meshes(MeshInstance3D* body_mesh_inst, MeshInstance3D* wheel_mesh_inst, MeshInstance3D* beam_mesh_inst);

    // FlexBody, MeshWheel, Prop & ManagedMaterials API
    void load_flexbody_meshes(const Dictionary& mesh_buffers);
    bool has_flexbodies() const;
    Array get_managed_materials() const;
    Array get_flexbody_infos() const;
    Array get_wheel_rim_infos() const;
    Array get_prop_infos() const;
    void update_flexbody_visuals(const Array& flex_instances, const Array& tire_instances, const Array& rim_instances, const Array& prop_instances);

    // Driving & simulation controls
    void set_throttle(double value);
    void set_brake(double value);
    void set_steering(double value);
    void set_steering_sensitivity(double value);
    void set_reverse(bool reverse);
    void toggle_reverse();
    void set_parking_brake(bool engaged);
    void toggle_parking_brake();
    void shift_up();
    void shift_down();
    void set_gearbox_mode(int mode);
    int  get_gearbox_mode() const;
    void toggle_gearbox_mode();
    void set_paused(bool paused);
    bool is_paused() const;
    void set_beam_overlay_mode(int mode);
    int  get_beam_overlay_mode() const;

    // Telemetry getters
    String  get_vehicle_name() const;
    Vector3 get_vehicle_position() const;
    Vector3 get_vehicle_direction() const;
    Vector3 get_vehicle_up() const;
    Dictionary get_first_person_camera() const;
    Array get_headlight_transforms() const;
    double  get_speed_kmh() const;
    double  get_engine_rpm() const;
    int     get_current_gear() const;
    String  get_gear_string() const;
    int     get_node_count() const;
    int     get_beam_count() const;
    int     get_deformed_beam_count() const;
    int     get_broken_beam_count() const;
    int     get_wheel_count() const;
    int     get_active_ground_contacts() const;
    double  get_total_mass_kg() const;
    double  get_physics_step_time_ms() const;
    double  get_substep_time_us() const;
    int     get_last_substep_count() const;
    Dictionary get_telemetry_dict() const;

private:
    static Ref<ArrayMesh> build_triangle_mesh_from_vertices(const std::vector<RoR::RenderVertex>& verts, Ref<ArrayMesh> reuse_mesh);
    static Ref<ArrayMesh> build_line_mesh_from_vertices(const std::vector<RoR::RenderLineVertex>& verts, Ref<ArrayMesh> reuse_mesh);
    static Ref<ArrayMesh> build_indexed_mesh(
        const std::vector<Ogre::Vector3>& positions,
        const std::vector<Ogre::Vector3>& normals,
        const std::vector<Ogre::Vector2>& uvs,
        const std::vector<float>* damage_alphas,
        const std::vector<uint32_t>& indices,
        Ref<ArrayMesh> reuse_mesh);

    RoR::RoRWorld m_world;
    RoR::BeamOverlayMode m_beam_overlay_mode = RoR::BeamOverlayMode::ALL_STRESS;
    bool m_world_initialized = false;

    std::vector<RoR::RenderVertex> m_scratch_body_verts;
    std::vector<RoR::RenderVertex> m_scratch_wheel_verts;
    std::vector<RoR::RenderLineVertex> m_scratch_beam_verts;

    Ref<ArrayMesh> m_body_mesh;
    Ref<ArrayMesh> m_wheel_mesh;
    Ref<ArrayMesh> m_beam_mesh;
    std::vector<Ref<ArrayMesh>> m_flex_meshes;
    std::vector<Ref<ArrayMesh>> m_tire_meshes;
};

} // namespace godot
