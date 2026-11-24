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
    ClassDB::bind_method(D_METHOD("load_flexbody_meshes", "mesh_buffers"), &RoRSimulationNode::load_flexbody_meshes);
    ClassDB::bind_method(D_METHOD("has_flexbodies"), &RoRSimulationNode::has_flexbodies);
    ClassDB::bind_method(D_METHOD("get_managed_materials"), &RoRSimulationNode::get_managed_materials);
    ClassDB::bind_method(D_METHOD("get_flexbody_infos"), &RoRSimulationNode::get_flexbody_infos);
    ClassDB::bind_method(D_METHOD("get_wheel_rim_infos"), &RoRSimulationNode::get_wheel_rim_infos);
    ClassDB::bind_method(D_METHOD("get_prop_infos"), &RoRSimulationNode::get_prop_infos);
    ClassDB::bind_method(D_METHOD("update_flexbody_visuals", "flex_instances", "tire_instances", "rim_instances", "prop_instances"), &RoRSimulationNode::update_flexbody_visuals);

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
    ClassDB::bind_method(D_METHOD("get_first_person_camera"), &RoRSimulationNode::get_first_person_camera);
    ClassDB::bind_method(D_METHOD("get_headlight_transforms"), &RoRSimulationNode::get_headlight_transforms);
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

Ref<ArrayMesh> RoRSimulationNode::build_indexed_mesh(
    const std::vector<Ogre::Vector3>& positions,
    const std::vector<Ogre::Vector3>& normals,
    const std::vector<Ogre::Vector2>& uvs,
    const std::vector<float>* damage_alphas,
    const std::vector<uint32_t>& indices,
    Ref<ArrayMesh> reuse_mesh)
{
    Ref<ArrayMesh> mesh = reuse_mesh.is_valid() ? reuse_mesh : Ref<ArrayMesh>(memnew(ArrayMesh));
    mesh->clear_surfaces();
    if (positions.empty() || indices.empty()) return mesh;

    const int64_t vcount = static_cast<int64_t>(positions.size());
    const int64_t icount = static_cast<int64_t>(indices.size());

    PackedVector3Array g_pos;
    PackedVector3Array g_nrm;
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
        pw[i] = Vector3(positions[si].x, positions[si].y, positions[si].z);
        nw[i] = (si < normals.size()) ? Vector3(normals[si].x, normals[si].y, normals[si].z) : Vector3(0, 1, 0);
        uw[i] = (si < uvs.size()) ? Vector2(uvs[si].x, uvs[si].y) : Vector2(0, 0);
        float da = (damage_alphas && si < damage_alphas->size()) ? (*damage_alphas)[si] : 0.0f;
        cw[i] = Color(da, da, da, 1.0f);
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
    arrays[Mesh::ARRAY_COLOR] = g_col;
    arrays[Mesh::ARRAY_INDEX] = g_idx;

    mesh->add_surface_from_arrays(Mesh::PRIMITIVE_TRIANGLES, arrays);
    return mesh;
}

void RoRSimulationNode::load_flexbody_meshes(const Dictionary& mesh_buffers)
{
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
    m_world.LoadFlexBodyMeshes(cpp_bufs);
    m_flex_meshes.clear();
    m_tire_meshes.clear();
    if (const auto* a = m_world.GetActor())
    {
        m_flex_meshes.resize(a->ar_flexbodies.size());
        m_tire_meshes.resize(a->ar_wheel_visuals.size());
    }
}

bool RoRSimulationNode::has_flexbodies() const
{
    const auto* a = m_world.GetActor();
    return a && a->HasFlexBodies();
}

Array RoRSimulationNode::get_managed_materials() const
{
    Array out;
    const auto* a = m_world.GetActor();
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
    Array out;
    const auto* a = m_world.GetActor();
    if (!a) return out;
    for (const auto& fb : a->ar_flexbodies)
    {
        Dictionary d;
        d["mesh"] = String(fb.GetMeshName().c_str());
        d["material"] = String(fb.GetMaterialName().c_str());
        d["vertex_count"] = static_cast<int>(fb.GetPositions().size());
        d["index_count"] = static_cast<int>(fb.GetIndices().size());
        out.append(d);
    }
    return out;
}

Array RoRSimulationNode::get_wheel_rim_infos() const
{
    Array out;
    const auto* a = m_world.GetActor();
    if (!a) return out;
    for (const auto& wv : a->ar_wheel_visuals)
    {
        Dictionary d;
        d["wheel_idx"] = wv.GetWheelIndex();
        d["rim_mesh"] = String(wv.GetRimMeshName().c_str());
        d["band_material"] = String(wv.GetBandMaterialName().c_str());
        auto it = a->ar_loaded_meshes.find(wv.GetRimMeshName());
        if (it != a->ar_loaded_meshes.end())
        {
            d["rim_material"] = String(it->second.materialName.c_str());
            d["static_mesh"] = build_indexed_mesh(it->second.positions, it->second.normals, it->second.uvs, nullptr, it->second.indices, Ref<ArrayMesh>());
        }
        else
        {
            d["rim_material"] = String("");
        }
        out.append(d);
    }
    return out;
}

Array RoRSimulationNode::get_prop_infos() const
{
    Array out;
    const auto* a = m_world.GetActor();
    if (!a) return out;
    for (const auto& pd : a->ar_prop_defs)
    {
        const std::string& mname = pd.isSteeringWheel ? pd.steerMeshName : pd.meshName;
        auto it = a->ar_loaded_meshes.find(mname);
        if (it == a->ar_loaded_meshes.end()) continue;
        Dictionary d;
        d["mesh"] = String(mname.c_str());
        d["material"] = String(it->second.materialName.c_str());
        d["is_steering"] = pd.isSteeringWheel;
        d["static_mesh"] = build_indexed_mesh(it->second.positions, it->second.normals, it->second.uvs, nullptr, it->second.indices, Ref<ArrayMesh>());
        out.append(d);
    }
    return out;
}

void RoRSimulationNode::update_flexbody_visuals(
    const Array& flex_instances,
    const Array& tire_instances,
    const Array& rim_instances,
    const Array& prop_instances)
{
    auto* a = m_world.GetActor();
    if (!a) return;

    a->UpdateFlexBodies();

    const size_t nFlex = a->ar_flexbodies.size();
    if (m_flex_meshes.size() != nFlex) m_flex_meshes.resize(nFlex);
    for (size_t i = 0; i < nFlex && static_cast<int>(i) < flex_instances.size(); ++i)
    {
        MeshInstance3D* mi = Object::cast_to<MeshInstance3D>(flex_instances[static_cast<int>(i)]);
        if (!mi) continue;
        const auto& fb = a->ar_flexbodies[i];
        m_flex_meshes[i] = build_indexed_mesh(
            fb.GetPositions(), fb.GetNormals(), fb.GetUVs(), &fb.GetDamageAlphas(), fb.GetIndices(), m_flex_meshes[i]);
        mi->set_mesh(m_flex_meshes[i]);
    }

    const size_t nWheels = a->ar_wheel_visuals.size();
    if (m_tire_meshes.size() != nWheels) m_tire_meshes.resize(nWheels);
    for (size_t i = 0; i < nWheels; ++i)
    {
        const auto& wv = a->ar_wheel_visuals[i];
        if (static_cast<int>(i) < tire_instances.size())
        {
            MeshInstance3D* tmi = Object::cast_to<MeshInstance3D>(tire_instances[static_cast<int>(i)]);
            if (tmi)
            {
                m_tire_meshes[i] = build_indexed_mesh(
                    wv.GetTirePositions(), wv.GetTireNormals(), wv.GetTireUVs(), nullptr, wv.GetTireIndices(), m_tire_meshes[i]);
                tmi->set_mesh(m_tire_meshes[i]);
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
    for (const auto& pd : a->ar_prop_defs)
    {
        const std::string& mname = pd.isSteeringWheel ? pd.steerMeshName : pd.meshName;
        if (a->ar_loaded_meshes.find(mname) == a->ar_loaded_meshes.end()) continue;
        if (propSlot >= prop_instances.size()) break;
        MeshInstance3D* pmi = Object::cast_to<MeshInstance3D>(prop_instances[propSlot++]);
        if (!pmi) continue;

        Ogre::Vector3 ppos;
        Ogre::Quaternion prot;
        if (RoR::ComputeNodeFrameTransform(*a, pd.refNode, pd.xNode, pd.yNode, pd.offset, pd.rotDeg, ppos, prot))
        {
            if (pd.isSteeringWheel)
            {
                // Exact original Rigs of Rods GfxActor::UpdateProps() steering wheel orientation:
                // brot = Quaternion(Degree(-59.0), UNIT_X) * Quaternion(Degree(hydro_dir * rot_deg), UNIT_Y)
                Ogre::Quaternion brot(Ogre::Degree(-59.0f), Ogre::Vector3::UNIT_X);
                brot = brot * Ogre::Quaternion(Ogre::Degree(a->ar_hydro_dir_state * pd.steerMaxAngle), Ogre::Vector3::UNIT_Y);
                ppos = ppos + prot * pd.steerOffset;
                prot = prot * brot;
            }
            Quaternion gq(prot.x, prot.y, prot.z, prot.w);
            gq.normalize();
            pmi->set_global_transform(Transform3D(Basis(gq), Vector3(ppos.x, ppos.y, ppos.z)));
        }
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

Dictionary RoRSimulationNode::get_first_person_camera() const
{
    Dictionary d;
    const auto* a = m_world.GetActor();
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
    if (!a->ar_cinecam_nodes.empty())
    {
        // Pick the interior driver cinecam: prefer the cinecam closest to the steering wheel prop if present,
        // otherwise pick the first cinecam inside the vehicle width.
        Ogre::Vector3 steerPos = Ogre::Vector3::ZERO;
        bool hasSteer = false;
        for (const auto& pd : a->ar_prop_defs)
        {
            if (pd.isSteeringWheel)
            {
                Ogre::Quaternion prot;
                if (RoR::ComputeNodeFrameTransform(*a, pd.refNode, pd.xNode, pd.yNode, pd.offset, pd.rotDeg, steerPos, prot))
                {
                    steerPos = steerPos + prot * pd.steerOffset;
                    hasSteer = true;
                    break;
                }
            }
        }

        RoR::NodeNum_t bestNode = a->ar_cinecam_nodes[0];
        if (hasSteer)
        {
            float bestD2 = std::numeric_limits<float>::max();
            for (RoR::NodeNum_t cn : a->ar_cinecam_nodes)
            {
                if (cn < a->ar_num_nodes)
                {
                    float d2 = a->ar_nodes[cn].AbsPosition.squaredDistance(steerPos);
                    if (d2 < bestD2)
                    {
                        bestD2 = d2;
                        bestNode = cn;
                    }
                }
            }
        }
        eyePos = a->ar_nodes[bestNode].AbsPosition;
    }
    else
    {
        eyePos = a->ar_nodes[a->ar_main_camera_node_pos].AbsPosition + up * 0.85f;
    }

    d["valid"] = true;
    d["pos"] = Vector3(eyePos.x, eyePos.y, eyePos.z);
    d["forward"] = Vector3(fwd.x, fwd.y, fwd.z);
    d["up"] = Vector3(up.x, up.y, up.z);
    return d;
}

Array RoRSimulationNode::get_headlight_transforms() const
{
    Array out;
    const auto* a = m_world.GetActor();
    if (!a || a->ar_num_nodes <= 224) return out;

    // Accord pop-up headlight node pairs:
    // Left pocket: outer-back=84, inner-back=224, outer-front=212, inner-front=222
    // Right pocket: outer-back=85, inner-back=223, outer-front=205, inner-front=221
    struct PocketSpec { int outerBack; int innerBack; float sideSign; };
    const PocketSpec specs[2] = {
        { 84, 224,  1.0f }, // Left headlight (+Z)
        { 85, 223, -1.0f }  // Right headlight (-Z)
    };

    Ogre::Vector3 carFwd = a->GetDirection().normalisedCopy();
    if (carFwd.squaredLength() < 0.01f) carFwd = Ogre::Vector3(-1, 0, 0);

    for (const auto& sp : specs)
    {
        Ogre::Vector3 pOut = a->ar_nodes[sp.outerBack].AbsPosition;
        Ogre::Vector3 pIn  = a->ar_nodes[sp.innerBack].AbsPosition;
        // Hinge center along rear top seam of the headlight pocket
        Ogre::Vector3 center = (pOut + pIn) * 0.5f;

        // Right vector (+X in Godot Transform3D points to car's right side)
        Ogre::Vector3 rightVec = (sp.sideSign > 0.0f) ? (pIn - pOut) : (pOut - pIn);
        if (rightVec.squaredLength() < 1e-6f) continue;
        rightVec.normalise();

        // Orthogonalize forward against rightVec so housing stays aligned with nose
        Ogre::Vector3 fwdVec = carFwd - rightVec * carFwd.dotProduct(rightVec);
        if (fwdVec.squaredLength() < 1e-6f) fwdVec = carFwd;
        fwdVec.normalise();

        // Up vector: in right-handed coords where -Z = fwd and +X = right, +Y = (-fwd) x right = right x fwd?
        // Verify: right=(0,0,-1), fwd=(-1,0,0) => (-fwd) x right = (1,0,0) x (0,0,-1) = (0,1,0)!
        Ogre::Vector3 backVec = -fwdVec;
        Ogre::Vector3 upVec = backVec.crossProduct(rightVec);
        if (upVec.squaredLength() < 1e-6f) upVec = Ogre::Vector3::UNIT_Y;
        upVec.normalise();

        // Re-orthogonalize rightVec
        rightVec = upVec.crossProduct(backVec).normalisedCopy();

        // Align hinge right at the rear seam of the Accord's front headlight pocket (zero bumper overhang)
        Ogre::Vector3 hingePos = center + backVec * 0.21f - upVec * 0.048f;

        Basis basis(
            Vector3(rightVec.x, rightVec.y, rightVec.z),
            Vector3(upVec.x, upVec.y, upVec.z),
            Vector3(backVec.x, backVec.y, backVec.z)
        );
        out.append(Transform3D(basis, Vector3(hingePos.x, hingePos.y, hingePos.z)));
    }
    return out;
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
