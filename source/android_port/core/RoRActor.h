/*
    This source file is part of Rigs of Rods
    Copyright 2005-2012 Pierre-Michel Ricordel
    Copyright 2007-2012 Thomas Fischer
    Copyright 2013-2024 Petr Ohlidal

    Rigs of Rods is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License version 3, as
    published by the Free Software Foundation.
*/

#pragma once

#include "OgreMathCompat.h"
#include "SimConstants.h"
#include "SimData.h"
#include "Differentials.h"
#include "Engine.h"
#include "FlexBody.h"
#include "PointColDetector.h"

#include <memory>
#include <string>
#include <unordered_map>
#include <vector>

namespace RoR {

class Collisions;

class Actor
{
public:
    Actor();
    ~Actor();

    bool LoadFromTruckText(
        const std::string& truckContent,
        const std::string& filename,
        const Ogre::Vector3& spawnPos,
        const Ogre::Quaternion& spawnRot = Ogre::Quaternion::IDENTITY,
        const std::string& torqueModelsText = "",
        const std::string& inertiaModelsText = "");

    bool LoadFromTruckFile(
        const std::string& filePath,
        const Ogre::Vector3& spawnPos,
        const Ogre::Quaternion& spawnRot = Ogre::Quaternion::IDENTITY,
        const std::string& torqueModelsText = "",
        const std::string& inertiaModelsText = "");

    void StepPhysics(Collisions* collisions, float gravity, bool doUpdate, int num_steps);
    void ResetPosition(const Ogre::Vector3& spawnPos, const Ogre::Quaternion& spawnRot = Ogre::Quaternion::IDENTITY);
    void SoftReset();
    void LoadFlexBodyMeshes(const std::unordered_map<std::string, std::vector<uint8_t>>& meshBuffers);
    void UpdateFlexBodies();
    bool HasFlexBodies() const { return !ar_flexbodies.empty(); }

    // Control inputs
    void SetThrottle(float throttle);
    void SetBrake(float brake);
    void SetSteering(float steer);
    void SetParkingBrake(bool engaged);
    void ToggleParkingBrake();
    void SetReverse(bool reverse);
    void ToggleReverse();
    void ShiftGearUp();
    void ShiftGearDown();
    void ToggleGearboxMode();
    void SetCommandInput(int cmdIndex, float val);

    // State & telemetry queries
    Ogre::Vector3 GetPosition() const { return m_avg_node_position; }
    Ogre::Vector3 GetCameraDir() const;
    Ogre::Vector3 GetCameraRoll() const;
    Ogre::Vector3 GetDirection() const;
    Ogre::Vector3 GetUp() const;
    Ogre::Vector3 GetGForces() const { return m_camera_local_gforces_cur; }
    float GetSpeedMs() const;
    float GetSpeedKmh() const { return GetSpeedMs() * 3.6f; }
    float GetRotation() const;
    int   GetBrokenBeamCount() const;
    int   GetDeformedBeamCount() const;
    int   GetActiveGroundContacts() const;
    int   GetNumActiveConnectedBeams(int nodeid) const;
    void  RecalculateNodeMasses();
    void  CalculateAveragePosition();
    void  UpdateBoundingBoxes();
    void  UpdatePhysicsOrigin();
    void  CalcNodeConnectivityGraph();

    // Public physics data (matching upstream RoR naming for Engine/PointColDetector compatibility)
    ActorInstanceID_t ar_instance_id = 0;
    ActorState        ar_state = ActorState::LOCAL_SIMULATED;
    ActorType         ar_driveable = TRUCK;
    bool              ar_physics_paused = false;
    bool              ar_ongoing_reset = false;
    bool              ar_arcade_controls = false;
    std::string       ar_design_name;
    std::string       ar_filename;

    Ogre::Vector3     ar_origin = Ogre::Vector3::ZERO;
    Ogre::Vector3     m_spawn_position = Ogre::Vector3::ZERO;
    Ogre::Quaternion  m_spawn_rotation = Ogre::Quaternion::IDENTITY;

    // Nodes
    std::vector<node_t>        ar_nodes_storage;
    node_t*                    ar_nodes = nullptr;
    int                        ar_num_nodes = 0;
    std::vector<int>           ar_nodes_id;
    std::vector<std::string>   ar_nodes_name;
    std::vector<Ogre::Vector3> ar_nodes_spawn_offsets;
    std::vector<float>         ar_nodes_override_loadweights;
    std::vector<float>         ar_minimass;
    std::vector<float>         ar_initial_node_masses;
    std::vector<Ogre::Vector3> ar_initial_node_positions;
    bool                       ar_minimass_skip_loaded_nodes = false;
    float                      ar_dry_mass = 1000.0f;
    float                      ar_load_mass = 0.0f;
    int                        ar_masscount = 0;
    float                      ar_total_mass = 0.0f;

    // Beams & Shocks
    std::vector<beam_t>        ar_beams_storage;
    beam_t*                    ar_beams = nullptr;
    int                        ar_num_beams = 0;
    std::vector<bool>          ar_beams_invisible;
    std::vector<bool>          ar_beams_user_defined;
    std::vector<float>         ar_initial_beam_lengths;
    std::vector<float>         ar_initial_beam_strengths;
    std::vector<float>         ar_initial_beam_maxposstress;
    std::vector<float>         ar_initial_beam_maxnegstress;
    std::vector<float>         ar_initial_beam_minmaxstress;

    std::vector<shock_t>       ar_shocks_storage;
    shock_t*                   ar_shocks = nullptr;
    int                        ar_num_shocks = 0;
    bool                       ar_has_active_shocks = false;
    int                        m_stabilizer_shock_request = 0;
    float                      m_stabilizer_shock_ratio = 0.0f;
    float                      m_stabilizer_shock_sleep = 0.0f;

    // Wheels & Differentials
    wheel_t                    ar_wheels[MAX_WHEELS] = {};
    int                        ar_num_wheels = 0;
    int                        m_proped_wheel_pairs[MAX_WHEELS] = {};
    int                        m_num_proped_wheels = 0;
    std::vector<wheeldetacher_t> ar_wheeldetachers;

    Differential*              m_wheel_diffs[MAX_WHEELS] = {};
    int                        m_num_wheel_diffs = 0;
    Differential*              m_axle_diffs[MAX_WHEELS] = {};
    int                        m_num_axle_diffs = 0;
    std::unique_ptr<TransferCase> m_transfer_case;
    bool                       m_has_axles_section = false;

    // Engine, Brakes & Driving Aids
    std::unique_ptr<Engine>    ar_engine;
    float                      ar_brake = 0.0f;
    float                      ar_brake_force = 30000.0f;
    float                      m_handbrake_force = 60000.0f;
    bool                       ar_parking_brake = false;
    float                      ar_wheel_speed = 0.0f;
    float                      ar_wheel_spin = 0.0f;
    float                      ar_avg_wheel_speed = 0.0f;

    bool                       tc_mode = false;
    bool                       tc_pulse_state = false;
    float                      tc_timer = 0.0f;
    float                      tc_pulse_time = 2000.0f;
    float                      tc_ratio = 1.0f;
    float                      tc_wheelslip_constant = 0.25f;
    bool                       m_tractioncontrol = false;

    bool                       alb_mode = false;
    bool                       alb_pulse_state = false;
    float                      alb_timer = 0.0f;
    float                      alb_pulse_time = 2000.0f;
    float                      alb_minspeed = 0.0f;
    float                      alb_ratio = 1.0f;
    bool                       m_antilockbrake = false;

    // Hydros & Steering
    std::vector<hydrobeam_t>   ar_hydros;
    float                      ar_hydro_dir_command = 0.0f;
    float                      ar_hydro_dir_state = 0.0f;
    float                      ar_hydro_dir_wheel_display = 0.0f;
    bool                       ar_hydro_speed_coupling_active = true;
    bool                       ar_hydro_speed_coupling_enabled = true;
    float                      ar_steering_sensitivity = 1.0f;
    float                      ar_hydro_aileron_command = 0.0f;
    float                      ar_hydro_aileron_state = 0.0f;
    float                      ar_hydro_rudder_command = 0.0f;
    float                      ar_hydro_rudder_state = 0.0f;
    float                      ar_hydro_elevator_command = 0.0f;
    float                      ar_hydro_elevator_state = 0.0f;

    // Commands & Rotators
    CmdKeyArray                ar_command_key;
    bool                       m_has_command_beams = false;
    std::vector<rotator_t>     ar_rotators_storage;
    rotator_t*                 ar_rotators = nullptr;
    int                        ar_num_rotators = 0;
    bool                       ar_engine_hydraulics_ready = true;

    // Cameras
    NodeNum_t                  ar_camera_node_pos[MAX_CAMERAS] = {};
    NodeNum_t                  ar_camera_node_dir[MAX_CAMERAS] = {};
    NodeNum_t                  ar_camera_node_roll[MAX_CAMERAS] = {};
    int                        ar_num_cameras = 0;
    NodeNum_t                  ar_main_camera_node_pos = 0;
    NodeNum_t                  ar_main_camera_node_dir = 0;
    NodeNum_t                  ar_main_camera_node_roll = 0;
    Ogre::Quaternion           ar_main_camera_dir_corr = Ogre::Quaternion::IDENTITY;
    std::vector<NodeNum_t>     ar_cinecam_nodes;

    // Cabs & Submeshes (deformable body geometry + intra-actor collisions)
    std::vector<SubmeshCabTri> ar_submesh_tris;
    int                        ar_cabs[MAX_CABS * 3] = {};
    int                        ar_num_cabs = 0;
    int                        ar_collcabs[MAX_CABS] = {};
    int                        ar_num_collcabs = 0;
    collcab_rate_t             ar_intra_collcabrate[MAX_CABS] = {};
    int                        ar_num_contacters = 0;
    int                        ar_num_contactable_nodes = 0;
    float                      ar_collision_range = DEFAULT_COLLISION_RANGE;
    ground_model_t             ar_submesh_ground_model;
    std::vector<std::vector<int>> ar_node_to_node_connections;
    std::vector<std::vector<int>> ar_node_to_beam_connections;

    Ogre::AxisAlignedBox       ar_bounding_box;
    bool                       ar_disable_aerodyn_turbulent_drag = false;

    // FlexBodies, Props, ManagedMaterials & MeshWheel visuals
    std::vector<ManagedMaterialDef> ar_managed_materials;
    std::vector<FlexBodyDef>        ar_flexbody_defs;
    std::vector<PropDef>            ar_prop_defs;
    std::vector<FlexBodyInstance>   ar_flexbodies;
    std::vector<FlexWheelVisual>    ar_wheel_visuals;
    std::unordered_map<std::string, RawMeshData> ar_loaded_meshes;

private:
    void CalcNodes(Collisions* collisions, float gravity);
    void CalcDifferentials();
    void CalcWheels(bool doUpdate, int num_steps);
    void CalcShocks(bool doUpdate, int num_steps);
    void CalcHydros();
    void CalcCommands(bool doUpdate);
    void CalcTruckEngine(bool doUpdate);
    void CalcBeams(bool trigger_hooks);
    void CalcShocks2(int i, Ogre::Real difftoBeamL, Ogre::Real& k, Ogre::Real& d, Ogre::Real v);
    void CalcShocks3(int i, Ogre::Real difftoBeamL, Ogre::Real& k, Ogre::Real& d, Ogre::Real v);
    void CalcCabCollisions();

    void BuildWheelNodesAndBeams(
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
        const std::string& band_material);

    std::unique_ptr<PointColDetector> m_intra_point_col_detector;
    Ogre::Vector3 m_avg_node_position = Ogre::Vector3::ZERO;
    Ogre::Vector3 m_camera_gforces_accu = Ogre::Vector3::ZERO;
    Ogre::Vector3 m_camera_local_gforces_cur = Ogre::Vector3::ZERO;
    std::vector<NodeNum_t> m_submesh_texcoord_nodes;
    std::vector<std::pair<float, float>> m_submesh_texcoords;
    std::unordered_map<int, NodeNum_t> m_node_id_to_index;
    std::unordered_map<std::string, NodeNum_t> m_node_name_to_index;
    CmdKeyInertiaConfig m_inertia_cfg;
};

} // namespace RoR
