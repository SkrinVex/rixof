/*
    This source file is part of Rigs of Rods Android Port (Godot 4 GDExtension)
    Copyright 2005-2012 Pierre-Michel Ricordel
    Copyright 2007-2012 Thomas Fischer
    Copyright 2013-2024 Petr Ohlidal

    Rigs of Rods is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License version 3, as
    published by the Free Software Foundation.
*/

#include "RoRSimulationNode.h"

#include <godot_cpp/classes/mesh.hpp>
#include <godot_cpp/core/class_db.hpp>
#include <godot_cpp/variant/utility_functions.hpp>

using namespace godot;

namespace {

static std::string to_std_string(const String& s)
{
    CharString utf8 = s.utf8();
    return std::string(utf8.get_data() ? utf8.get_data() : "");
}

} // namespace

void RoRSimulationNode::_bind_methods()
{
    ClassDB::bind_method(D_METHOD("init_world", "ground_models_cfg", "torque_models_cfg", "inertia_models_cfg"), &RoRSimulationNode::init_world);
    ClassDB::bind_method(D_METHOD("load_vehicle_from_text", "truck_text", "filename", "spawn_offset"), &RoRSimulationNode::load_vehicle_from_text, DEFVAL(Vector3()));
    ClassDB::bind_method(D_METHOD("reset_vehicle"), &RoRSimulationNode::reset_vehicle);

    ClassDB::bind_method(D_METHOD("step_simulation", "delta"), &RoRSimulationNode::step_simulation);
    ClassDB::bind_method(D_METHOD("step_exact_substeps", "num_steps"), &RoRSimulationNode::step_exact_substeps);

    ClassDB::bind_method(D_METHOD("build_terrain_mesh"), &RoRSimulationNode::build_terrain_mesh);
    ClassDB::bind_method(D_METHOD("get_obstacle_boxes"), &RoRSimulationNode::get_obstacle_boxes);
    ClassDB::bind_method(D_METHOD("update_vehicle_meshes", "body_mesh_inst", "wheel_mesh_inst", "beam_mesh_inst"), &RoRSimulationNode::update_vehicle_meshes);

    ClassDB::bind_method(D_METHOD("set_throttle", "value"), &RoRSimulationNode::set_throttle);
    ClassDB::bind_method(D_METHOD("set_brake", "value"), &RoRSimulationNode::set_brake);
    ClassDB::bind_method(D_METHOD("set_steering", "value"), &RoRSimulationNode::set_steering);
    ClassDB::bind_method(D_METHOD("set_steering_sensitivity", "value"), &RoRSimulationNode::set_steering_sensitivity);
    ClassDB::bind_method(D_METHOD("set_reverse", "reverse"), &RoRSimulationNode::set_reverse);
    ClassDB::bind_method(D_METHOD("toggle_reverse"), &RoRSimulationNode::toggle_reverse);
    ClassDB::bind_method(D_METHOD("set_parking_brake", "engaged"), &RoRSimulationNode::set_parking_brake);
    ClassDB::bind_method(D_METHOD("toggle_parking_brake"), &RoRSimulationNode::toggle_parking_brake);
    ClassDB::bind_method(D_METHOD("shift_up"), &RoRSimulationNode::shift_up);
    ClassDB::bind_method(D_METHOD("shift_down"), &RoRSimulationNode::shift_down);
    ClassDB::bind_method(D_METHOD("set_gearbox_mode", "mode"), &RoRSimulationNode::set_gearbox_mode);
    ClassDB::bind_method(D_METHOD("get_gearbox_mode"), &RoRSimulationNode::get_gearbox_mode);
    ClassDB::bind_method(D_METHOD("toggle_gearbox_mode"), &RoRSimulationNode::toggle_gearbox_mode);
    ClassDB::bind_method(D_METHOD("set_paused", "paused"), &RoRSimulationNode::set_paused);
    ClassDB::bind_method(D_METHOD("is_paused"), &RoRSimulationNode::is_paused);
    ClassDB::bind_method(D_METHOD("set_beam_overlay_mode", "mode"), &RoRSimulationNode::set_beam_overlay_mode);
    ClassDB::bind_method(D_METHOD("get_beam_overlay_mode"), &RoRSimulationNode::get_beam_overlay_mode);

    ClassDB::bind_method(D_METHOD("get_vehicle_name"), &RoRSimulationNode::get_vehicle_name);
    ClassDB::bind_method(D_METHOD("get_vehicle_position"), &RoRSimulationNode::get_vehicle_position);
    ClassDB::bind_method(D_METHOD("get_vehicle_direction"), &RoRSimulationNode::get_vehicle_direction);
    ClassDB::bind_method(D_METHOD("get_vehicle_up"), &RoRSimulationNode::get_vehicle_up);
    ClassDB::bind_method(D_METHOD("get_speed_kmh"), &RoRSimulationNode::get_speed_kmh);
    ClassDB::bind_method(D_METHOD("get_engine_rpm"), &RoRSimulationNode::get_engine_rpm);
    ClassDB::bind_method(D_METHOD("get_current_gear"), &RoRSimulationNode::get_current_gear);
    ClassDB::bind_method(D_METHOD("get_gear_string"), &RoRSimulationNode::get_gear_string);
    ClassDB::bind_method(D_METHOD("get_node_count"), &RoRSimulationNode::get_node_count);
    ClassDB::bind_method(D_METHOD("get_beam_count"), &RoRSimulationNode::get_beam_count);
    ClassDB::bind_method(D_METHOD("get_deformed_beam_count"), &RoRSimulationNode::get_deformed_beam_count);
    ClassDB::bind_method(D_METHOD("get_broken_beam_count"), &RoRSimulationNode::get_broken_beam_count);
    ClassDB::bind_method(D_METHOD("get_wheel_count"), &RoRSimulationNode::get_wheel_count);
    ClassDB::bind_method(D_METHOD("get_active_ground_contacts"), &RoRSimulationNode::get_active_ground_contacts);
    ClassDB::bind_method(D_METHOD("get_total_mass_kg"), &RoRSimulationNode::get_total_mass_kg);
    ClassDB::bind_method(D_METHOD("get_physics_step_time_ms"), &RoRSimulationNode::get_physics_step_time_ms);
    ClassDB::bind_method(D_METHOD("get_substep_time_us"), &RoRSimulationNode::get_substep_time_us);
    ClassDB::bind_method(D_METHOD("get_last_substep_count"), &RoRSimulationNode::get_last_substep_count);
    ClassDB::bind_method(D_METHOD("get_telemetry_dict"), &RoRSimulationNode::get_telemetry_dict);
}

bool RoRSimulationNode::init_world(const String& ground_models_cfg, const String& torque_models_cfg, const String& inertia_models_cfg)
{
    m_world_initialized = m_world.Initialize(
        to_std_string(ground_models_cfg),
        to_std_string(torque_models_cfg),
        to_std_string(inertia_models_cfg));
    return m_world_initialized;
}

bool RoRSimulationNode::load_vehicle_from_text(const String& truck_text, const String& filename, const Vector3& spawn_offset)
{
    if (!m_world_initialized)
        init_world("", "", "");
    return m_world.LoadVehicleFromText(
        to_std_string(truck_text),
        to_std_string(filename),
        Ogre::Vector3(spawn_offset.x, spawn_offset.y, spawn_offset.z));
}

void RoRSimulationNode::reset_vehicle()
{
    m_world.ResetVehicle();
}

void RoRSimulationNode::step_simulation(double delta)
{
    m_world.StepFrame(static_cast<float>(delta));
}

void RoRSimulationNode::step_exact_substeps(int num_steps)
{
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

Ref<ArrayMesh> RoRSimulationNode::build_terrain_mesh()
{
    std::vector<RoR::RenderVertex> verts;
    m_world.BuildTerrainTriangles(verts, 422.0f, 602.0f, 422.0f, 602.0f, 2.0f);
    return build_triangle_mesh_from_vertices(verts, Ref<ArrayMesh>());
}

Array RoRSimulationNode::get_obstacle_boxes() const
{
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
    if (!m_world.GetActor()) return;

    if (body_mesh_inst)
    {
        m_world.BuildDeformableBodyTriangles(m_scratch_body_verts);
        m_body_mesh = build_triangle_mesh_from_vertices(m_scratch_body_verts, m_body_mesh);
        body_mesh_inst->set_mesh(m_body_mesh);
    }
    if (wheel_mesh_inst)
    {
        m_world.BuildDeformableWheelTriangles(m_scratch_wheel_verts);
        m_wheel_mesh = build_triangle_mesh_from_vertices(m_scratch_wheel_verts, m_wheel_mesh);
        wheel_mesh_inst->set_mesh(m_wheel_mesh);
    }
    if (beam_mesh_inst)
    {
        m_world.BuildBeamSkeletonLines(m_scratch_beam_verts, m_beam_overlay_mode);
        m_beam_mesh = build_line_mesh_from_vertices(m_scratch_beam_verts, m_beam_mesh);
        beam_mesh_inst->set_mesh(m_beam_mesh);
    }
}

void RoRSimulationNode::set_throttle(double value)
{
    if (auto* a = m_world.GetActor()) a->SetThrottle(static_cast<float>(value));
}

void RoRSimulationNode::set_brake(double value)
{
    if (auto* a = m_world.GetActor()) a->SetBrake(static_cast<float>(value));
}

void RoRSimulationNode::set_steering(double value)
{
    if (auto* a = m_world.GetActor()) a->SetSteering(static_cast<float>(value));
}

void RoRSimulationNode::set_steering_sensitivity(double value)
{
    if (auto* a = m_world.GetActor()) a->ar_steering_sensitivity = static_cast<float>(value);
}

void RoRSimulationNode::set_reverse(bool reverse)
{
    if (auto* a = m_world.GetActor()) a->SetReverse(reverse);
}

void RoRSimulationNode::toggle_reverse()
{
    if (auto* a = m_world.GetActor()) a->ToggleReverse();
}

void RoRSimulationNode::set_parking_brake(bool engaged)
{
    if (auto* a = m_world.GetActor()) a->SetParkingBrake(engaged);
}

void RoRSimulationNode::toggle_parking_brake()
{
    if (auto* a = m_world.GetActor()) a->ToggleParkingBrake();
}

void RoRSimulationNode::shift_up()
{
    if (auto* a = m_world.GetActor()) a->ShiftGearUp();
}

void RoRSimulationNode::shift_down()
{
    if (auto* a = m_world.GetActor()) a->ShiftGearDown();
}

void RoRSimulationNode::set_gearbox_mode(int mode)
{
    if (auto* a = m_world.GetActor(); a && a->ar_engine)
        a->ar_engine->setAutoMode(static_cast<RoR::SimGearboxMode>(mode));
}

int RoRSimulationNode::get_gearbox_mode() const
{
    if (const auto* a = m_world.GetActor(); a && a->ar_engine)
        return static_cast<int>(a->ar_engine->getAutoMode());
    return 0;
}

void RoRSimulationNode::toggle_gearbox_mode()
{
    if (auto* a = m_world.GetActor()) a->ToggleGearboxMode();
}

void RoRSimulationNode::set_paused(bool paused)
{
    if (auto* a = m_world.GetActor()) a->ar_physics_paused = paused;
}

bool RoRSimulationNode::is_paused() const
{
    const auto* a = m_world.GetActor();
    return a ? a->ar_physics_paused : false;
}

void RoRSimulationNode::set_beam_overlay_mode(int mode)
{
    int clamped = Ogre::Math::Clamp(mode, 0, 2);
    m_beam_overlay_mode = static_cast<RoR::BeamOverlayMode>(clamped);
}

int RoRSimulationNode::get_beam_overlay_mode() const
{
    return static_cast<int>(m_beam_overlay_mode);
}

String RoRSimulationNode::get_vehicle_name() const
{
    const auto* a = m_world.GetActor();
    return a ? String(a->ar_design_name.c_str()) : String("");
}

Vector3 RoRSimulationNode::get_vehicle_position() const
{
    const auto* a = m_world.GetActor();
    if (!a) return Vector3();
    Ogre::Vector3 p = a->GetPosition();
    return Vector3(p.x, p.y, p.z);
}

Vector3 RoRSimulationNode::get_vehicle_direction() const
{
    const auto* a = m_world.GetActor();
    if (!a) return Vector3(1, 0, 0);
    Ogre::Vector3 d = a->GetDirection();
    return Vector3(d.x, d.y, d.z);
}

Vector3 RoRSimulationNode::get_vehicle_up() const
{
    const auto* a = m_world.GetActor();
    if (!a) return Vector3(0, 1, 0);
    Ogre::Vector3 u = a->GetUp();
    return Vector3(u.x, u.y, u.z);
}

double RoRSimulationNode::get_speed_kmh() const
{
    const auto* a = m_world.GetActor();
    return a ? static_cast<double>(a->GetSpeedKmh()) : 0.0;
}

double RoRSimulationNode::get_engine_rpm() const
{
    const auto* a = m_world.GetActor();
    return (a && a->ar_engine) ? static_cast<double>(a->ar_engine->getRPM()) : 0.0;
}

int RoRSimulationNode::get_current_gear() const
{
    const auto* a = m_world.GetActor();
    return (a && a->ar_engine) ? a->ar_engine->getGear() : 0;
}

String RoRSimulationNode::get_gear_string() const
{
    int g = get_current_gear();
    if (g < 0) return String("R");
    if (g == 0) return String("N");
    return String::num_int64(g);
}

int RoRSimulationNode::get_node_count() const
{
    const auto* a = m_world.GetActor();
    return a ? a->ar_num_nodes : 0;
}

int RoRSimulationNode::get_beam_count() const
{
    const auto* a = m_world.GetActor();
    return a ? a->ar_num_beams : 0;
}

int RoRSimulationNode::get_deformed_beam_count() const
{
    const auto* a = m_world.GetActor();
    return a ? a->GetDeformedBeamCount() : 0;
}

int RoRSimulationNode::get_broken_beam_count() const
{
    const auto* a = m_world.GetActor();
    return a ? a->GetBrokenBeamCount() : 0;
}

int RoRSimulationNode::get_wheel_count() const
{
    const auto* a = m_world.GetActor();
    return a ? a->ar_num_wheels : 0;
}

int RoRSimulationNode::get_active_ground_contacts() const
{
    const auto* a = m_world.GetActor();
    return a ? a->GetActiveGroundContacts() : 0;
}

double RoRSimulationNode::get_total_mass_kg() const
{
    const auto* a = m_world.GetActor();
    return a ? static_cast<double>(a->ar_total_mass) : 0.0;
}

double RoRSimulationNode::get_physics_step_time_ms() const
{
    return m_world.GetPhysicsStepTimeMs();
}

double RoRSimulationNode::get_substep_time_us() const
{
    return m_world.GetSubstepTimeUs();
}

int RoRSimulationNode::get_last_substep_count() const
{
    return m_world.GetLastSubstepCount();
}

Dictionary RoRSimulationNode::get_telemetry_dict() const
{
    Dictionary d;
    d["name"] = get_vehicle_name();
    d["speed_kmh"] = get_speed_kmh();
    d["rpm"] = get_engine_rpm();
    d["gear"] = get_current_gear();
    d["gear_str"] = get_gear_string();
    d["nodes"] = get_node_count();
    d["beams"] = get_beam_count();
    d["deformed_beams"] = get_deformed_beam_count();
    d["broken_beams"] = get_broken_beam_count();
    d["wheels"] = get_wheel_count();
    d["contacts"] = get_active_ground_contacts();
    d["mass_kg"] = get_total_mass_kg();
    d["physics_ms"] = get_physics_step_time_ms();
    d["substep_us"] = get_substep_time_us();
    d["substeps"] = get_last_substep_count();
    return d;
}
