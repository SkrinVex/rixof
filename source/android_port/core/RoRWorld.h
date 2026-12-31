/*
    This source file is part of Rigs of Rods Android Port
    Copyright 2005-2012 Pierre-Michel Ricordel
    Copyright 2007-2012 Thomas Fischer
    Copyright 2013-2024 Petr Ohlidal

    Rigs of Rods is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License version 3, as
    published by the Free Software Foundation.
*/

#pragma once

#include "Collisions.h"
#include "RoRActor.h"
#include "RoRDummy.h"
#include "LicensePlate.h"
#include "Snowmen.h"

#include <atomic>
#include <condition_variable>
#include <functional>
#include <memory>
#include <mutex>
#include <string>
#include <thread>
#include <vector>

namespace RoR {

struct RenderVertex
{
    float px, py, pz;
    float nx, ny, nz;
    float r, g, b, a;
    float u, v;
};

struct RenderLineVertex
{
    float px, py, pz;
    float r, g, b, a;
};

enum class BeamOverlayMode : int
{
    ALL_STRESS = 0,
    SHOCKS_AND_HYDROS = 1,
    HIDDEN = 2
};

class ProvingGroundTerrain final : public TerrainHeightQuery
{
public:
    ProvingGroundTerrain();

    float getHeightAt(float x, float z) const override;
    Ogre::Vector3 getNormalAt(float x, float y, float z) const override;
    std::string getGroundModelNameAt(float x, float z) const override;
    const char* getGroundModelCStringAt(float x, float z) const override;

    static constexpr float WORLD_SIZE = 1024.0f;
    static constexpr float SPAWN_X = 512.0f;
    static constexpr float SPAWN_Z = 512.0f;
};

class HeightmapTerrain final : public TerrainHeightQuery
{
public:
    HeightmapTerrain() = default;

    void Configure(float worldSizeX, float worldSizeY, float worldSizeZ,
                   int gridW, int gridH, const std::vector<float>& heights,
                   const std::string& defaultGroundModel = "asphalt");
    void SetGroundModelMap(int mapW, int mapH, const std::vector<uint8_t>& data,
                           const std::vector<std::string>& palette);

    float getHeightAt(float x, float z) const override;
    Ogre::Vector3 getNormalAt(float x, float y, float z) const override;
    std::string getGroundModelNameAt(float x, float z) const override;
    const char* getGroundModelCStringAt(float x, float z) const override;
    bool isFlatTerrain(float& outHeight) const override { outHeight = m_flat_height; return m_is_flat; }
    float getMaxTerrainHeight() const override { return m_max_height; }

    float GetWorldSizeX() const { return m_world_x; }
    float GetWorldSizeY() const { return m_world_y; }
    float GetWorldSizeZ() const { return m_world_z; }
    int   GetGridW() const { return m_grid_w; }
    int   GetGridH() const { return m_grid_h; }

private:
    float m_world_x = 512.0f;
    float m_world_y = 1.0f;
    float m_world_z = 512.0f;
    int m_grid_w = 0;
    int m_grid_h = 0;
    bool m_is_flat = true;
    float m_flat_height = 0.0f;
    float m_max_height = 0.0f;
    std::vector<float> m_heights;
    std::string m_default_gm = "asphalt";
    int m_gm_w = 0;
    int m_gm_h = 0;
    std::vector<uint8_t> m_gm_map;
    std::vector<std::string> m_gm_palette;
};

class RoRWorld
{
public:
    RoRWorld();
    ~RoRWorld();

    bool Initialize(
        const std::string& groundModelsCfgText,
        const std::string& torqueModelsCfgText,
        const std::string& inertiaModelsCfgText);

    bool LoadProvingGround();
    bool LoadCustomTerrain(
        float worldSizeX,
        float worldSizeY,
        float worldSizeZ,
        const Ogre::Vector3& startPos,
        float gravity,
        int hmWidth,
        int hmHeight,
        const std::vector<float>& hmHeights);
    bool LoadCustomTerrainR16(
        float worldSizeX,
        float worldSizeY,
        float worldSizeZ,
        const Ogre::Vector3& startPos,
        float gravity,
        int hmWidth,
        int hmHeight,
        const uint16_t* raw16,
        size_t sampleCount);
    void SetTerrainGroundMap(
        int mapW,
        int mapH,
        const std::vector<uint8_t>& data,
        const std::vector<std::string>& palette);
    void  SetWaterLevel(bool enabled, float waterLine);
    void  SetWinterMode(bool on);
    /// What falls, how wet or icy the ground already is and how the wind blows. The game leads it (Weather.gd).
    struct Weather {
        float rain = 0.f, snow = 0.f, wet = 0.f, puddles = 0.f, ice = 0.f;  // 0..1
        Ogre::Vector3 wind = Ogre::Vector3::ZERO;                           // m/s
        float ambient_temp_c = 22.0f;                                       // deg C (-40..+45)
    };
    void  SetWeather(const Weather& w);
    void  SetAmbientTempC(float tempC);
    float GetAmbientTempC() const { return m_weather.ambient_temp_c; }
    const Weather& GetWeather() const { return m_weather; }
    /// GroundWeather::NOISE squared bytes: the noise the ground shaders use, so puddles and ice are where they are drawn
    void  SetWeatherNoise(std::vector<uint8_t> texels);
    bool  IsWinterMode() const { return m_winter; }
    /// Deep snow over the current map (winter mode); depth in metres, 0 = none. Call after the
    /// map's static collision meshes are in (they clear the snow under roads and yards).
    void  SetSnowDepth(float depth);
    /// Mud of the map: in every ellipse the hollows of the ground are filled up to `level`, at most `deepest` metres.
    struct MudZone { float x, z, rx, rz, level, deepest; };
    void  SetMud(const std::vector<MudZone>& zones);
    void  SetMudDepth(float x0, float z0, int nx, int nz, float cell, const std::vector<float>& depth, float water = -1e9f);   // painted; empty = none. water: its height in the hollows
    /// Terrain height under deep snow (ground, not snow surface).
    float GetGroundHeightAt(float x, float z) const;
    bool  HasWater() const { return m_has_water; }
    float GetWaterLevel() const { return m_water_line; }
    const HeightmapTerrain& GetCustomTerrain() const { return m_custom_terrain; }
    int AddTerrainCollisionMesh(
        const uint8_t* rormeshData,
        size_t rormeshSize,
        const Ogre::Vector3& pos,
        const Ogre::Vector3& rotDeg,
        const Ogre::Vector3& scale,
        bool modeStandard,
        const std::string& groundModelName);
    int AddTerrainCollisionBox(
        const Ogre::Vector3& pos,
        const Ogre::Vector3& rotDeg,
        const Ogre::Vector3& lo,
        const Ogre::Vector3& hi,
        const Ogre::Vector3& boxRotDeg,
        bool isRotating,
        bool isVirtual,
        const Ogre::Vector3& scale,
        const std::string& groundModelName = "concrete");

    static constexpr int MAX_WORLD_ACTORS = 36; // local vehicles + remote MP players + trailers/loads + dense simplified traffic (player cap: Main.gd MAX_VEHICLES)

    struct CouplerLock
    {
        int actorA = -1;
        int couplerA = -1;
        int actorB = -1; // -1 when only armed/prelocked waiting for proximity
        int couplerB = -1;
        bool locked = false;
        bool armed = false;
        float restDist = 0.0f;
        float age = 0.f;
        float overload = 0.f;
        bool failed = false;
    };

    struct NodeGrabState
    {
        bool active = false;
        int actorIdx = -1;
        NodeNum_t nodeIdx = NODENUM_INVALID;
        Ogre::Vector3 targetPos{0.0f, 0.0f, 0.0f};
        float strength = 1.0f; // multiplier
    };

    struct WorldTether
    {
        int id = 0;
        int actorA = -1;
        NodeNum_t nodeA = NODENUM_INVALID;
        int actorB = -1; // -1 => pinned to static world point worldAnchorB
        NodeNum_t nodeB = NODENUM_INVALID;
        Ogre::Vector3 worldAnchorB{0.0f, 0.0f, 0.0f};
        float restLength = 1.0f;
        float minLength = 0.25f;
        float maxLength = 35.0f;
        float spring = 180000.0f;
        float damp = 1800.0f;
        float breakForce = 650000.0f;
        float autoShrinkRate = 0.0f;
        float tieMaxStress = 100000.0f; // ties: tying stops above this tension (upstream ti_max_stress)
        int kind = 0; // 0 = tow rope / winch, 1 = cargo tie-down / crane sling, 2 = lockgroup rigid pin, 3 = world pin
        int group = -1;
        bool active = true;
        bool broken = false;
        bool tying = false;
        bool invisible = false;
    };

    struct TieStatusInfo
    {
        int totalCount = 0;
        int tiedCount = 0;
        bool isCraneTies = false;
        bool sharedRoot = false;   // several ties on one hook node: crane slings, not cargo tie-downs
    };

    struct ActiveHookLock
    {
        int actorA = -1;
        int hookIdx = -1;
        NodeNum_t hookNode = NODENUM_INVALID;
        int actorB = -1;
        NodeNum_t targetNode = NODENUM_INVALID;
        int state = 0; // 0 = unlocked, 1 = prelock (reeling in), 2 = locked
        float currentLength = 0.0f;
        float timer = 0.0f;
    };

    struct HookStatusInfo
    {
        int hookIdx = -1;
        int hookGroup = -1;
        NodeNum_t hookNode = NODENUM_INVALID;
        int state = 0;
        int targetActor = -1;
        NodeNum_t targetNode = NODENUM_INVALID;
        bool autoLock = false;
        bool visible = true;
    };

    struct RopeCableVisual
    {
        Ogre::Vector3 posA{0.0f, 0.0f, 0.0f};
        Ogre::Vector3 posB{0.0f, 0.0f, 0.0f};
        int kind = 0; // 0 = steel crane hoist / winch cable, 1 = active hook sling
        float radius = 0.011f;
        ActorInstanceID_t owner = ACTORINSTANCEID_INVALID, target = ACTORINSTANCEID_INVALID;
        int element = -1; // local beam or hook index, stable across vehicle reindexing
    };

    bool LoadVehicleFromText(const std::string& truckText, const std::string& filename, const Ogre::Vector3& spawnOffset = Ogre::Vector3::ZERO);
    // Section config ("sectionconfig") used by the NEXT actor creation (load/spawn/replace); reset after use.
    void SetPendingSectionConfig(const std::string& config) { m_pending_section_config = config; }
    const std::string& GetPendingSectionConfig() const { return m_pending_section_config; }
    const std::string& GetInertiaModelsText() const { return m_inertia_models_text; }
    const std::string& GetTorqueModelsText() const { return m_torque_models_text; }
    bool LoadVehicleFromFile(const std::string& filePath, const Ogre::Vector3& spawnOffset = Ogre::Vector3::ZERO);
    int  SpawnAdditionalVehicleFromText(const std::string& truckText, const std::string& filename);
    int  SpawnAdditionalVehicleAt(const std::string& truckText, const std::string& filename, const Ogre::Vector3& worldPos, float yawRad);
    int  SpawnRemoteVehicleAt(const std::string& truckText, const std::string& filename, const Ogre::Vector3& worldPos, float yawRad);
    bool ReplaceActiveVehicleFromText(const std::string& truckText, const std::string& filename);
    bool ReplaceVehicleAtFromText(int actorIdx, const std::string& truckText, const std::string& filename);
    bool RemoveActiveVehicle();
    bool RemoveVehicleAt(int actorIdx);
    struct PendingNetImpact
    {
        int sourceActorIdx = -1;
        int targetActorIdx = -1;
        Ogre::Vector3 worldPos{0.0f, 0.0f, 0.0f};
        Ogre::Vector3 impulse{0.0f, 0.0f, 0.0f};
        float impactSpeed = 0.0f;
        float attackerMass = 1500.0f;
    };

    bool SetActorNetworked(int actorIdx, bool networked);
    std::vector<uint8_t> PackActorNetworkState(int actorIdx, uint32_t timestampMs, bool compact = false, bool paused = false) const;
    bool PushActorNetworkState(int actorIdx, const uint8_t* data, size_t size, double localNowMs);
    void UpdateNetworkActors(double localNowMs);
    std::vector<PendingNetImpact> PopPendingNetImpacts();

    // Traffic (RoRTraffic.cpp)
    int  SpawnTrafficVehicleAt(const std::string& truckText, const std::string& filename, const Ogre::Vector3& worldPos, float yawRad);
    bool TrafficCaptureShape(int actorIdx);
    bool TrafficSetKinematic(int actorIdx, bool kinematic);
    void TrafficSetGhost(int actorIdx, bool ghost);
    bool IsTrafficActor(int actorIdx) const;
    bool IsTrafficKinematic(int actorIdx) const;
    /// Puts a kinematic traffic car on the ground at (x, z) heading `yaw` (0 = +Z, grows toward +X),
    /// moving at `speed` m/s with front wheels at `steerRad`. Returns the body origin used.
    Ogre::Vector3 TrafficDrive(int actorIdx, float x, float z, float yaw, float speed, float steerRad, float dt, float refY,
                               Ogre::Vector3* outRight = nullptr, Ogre::Vector3* outUp = nullptr, Ogre::Vector3* outFwd = nullptr);
    /// Auto road network (BETA): drivable road surfaces around (cx, cz) from the ground models
    /// of the terrain AND the static collision meshes, thinned to centre lines. Read-only on the
    /// static collision data, so it may run on a worker thread while the world steps.
    struct TrafficRoad
    {
        std::vector<Ogre::Vector3> points;   // ~4 m apart, on the surface
        float width = 6.0f;                  // road width estimate (m)
        float kind = 1.0f;                   // 1 = asphalt / concrete, 0.6 = gravel / dirt track
        int nodeA = -1, nodeB = -1;          // junction / dead-end ids
    };
    std::vector<TrafficRoad> TrafficScanRoads(float cx, float cz, float radius, float cell, bool includeTracks) const;
    void TrafficControls(int actorIdx, float throttle, float brake, float steer);

    // The player's own cars driven by the game (RoRVehicleAI.cpp, scripts/main/VehicleAI.gd).
    struct AiSense
    {
        bool valid = false, has_engine = false, engine_on = false;
        Ogre::Vector3 front = Ogre::Vector3::ZERO, rear = Ogre::Vector3::ZERO;   // axle centres
        Ogre::Vector3 dir = Ogre::Vector3::UNIT_Z, up = Ogre::Vector3::UNIT_Y, vel = Ogre::Vector3::ZERO;
        float nose = 0.0f, tail = 0.0f;       // body ahead of / behind the rear axle (m)
        float half_track = 0.0f, cog_height = 0.6f;
        float steer = 0.0f, throttle = 0.0f, rpm = 0.0f;
        int gear = 0, wheels = 0;
    };
    bool AiTake(int actorIdx, bool engine);
    void AiPark(int actorIdx);
    void AiDrive(int actorIdx, float throttle, float brake, float steer, int gear);
    AiSense GetAiSense(int actorIdx) const;
    std::vector<float> AiProbe(int actorIdx, const std::vector<float>& headings, float distance, int ignoreIdx) const;
    bool TrafficRestore(int actorIdx, const Ogre::Vector3& worldPos, float yawRad);
    std::vector<int> PopTrafficWakeEvents();
    bool ApplyRemoteImpact(int actorIdx, const Ogre::Vector3& worldPos, const Ogre::Vector3& impulse, float impactSpeed, float attackerMass);
    void LoadFlexBodyMeshes(const std::unordered_map<std::string, std::vector<uint8_t>>& meshBuffers);
    /// Drops and clods on their way: `life` ends where one hits a vehicle (BodyShell::Flight).
    struct Throw { Ogre::Vector3 from, speed; float late = 0.f, life = 0.f, drag = 0.f, fall = 0.f; };
    void StopAtVehicles(std::vector<Throw>& thrown) const;
    void LoadFlexBodyMeshesFor(int actorIdx, const std::unordered_map<std::string, std::vector<uint8_t>>& meshBuffers);

    // Inter-vehicle couplers (5th wheel, pintle hitch, drawbar, road-train chaining)
    bool ToggleCoupler(int actorIdx, int couplerIdx);
    int  ArmOrLockAllCouplers(int actorIdx);
    int  UnlockAllCouplers(int actorIdx);
    const std::vector<CouplerLock>& GetCouplerLocks() const { return m_coupler_locks; }
    bool FindNearestCompatibleCoupler(int actorIdx, int couplerIdx, int& outActor, int& outCoupler, float& outDist) const;
    bool IsActorCoupled(int actorIdx) const;

    // BeamNG / RoR SceneMouse Node Grabber (2000 Hz spring-damper)
    bool PickNearestNode(const Ogre::Vector3& rayOrigin, const Ogre::Vector3& rayDir, float maxRayDist,
                         int& outActorIdx, NodeNum_t& outNodeIdx, Ogre::Vector3& outNodePos) const;
    bool SetNodeGrab(int actorIdx, NodeNum_t nodeIdx, const Ogre::Vector3& targetPos, float strength = 1.0f);
    void ClearNodeGrab();
    const NodeGrabState& GetNodeGrab() const { return m_node_grab; }

    // Tow ropes, winches, world pins, cargo ties, and lockgroups
    int  AddWorldPinTether(int actorIdx, NodeNum_t nodeIdx, const Ogre::Vector3& anchorPos);
    int  AddVehicleTether(int actorA, NodeNum_t nodeA, int actorB, NodeNum_t nodeB,
                          float customRestLen = -1.0f, int kind = 0, float breakForce = 650000.0f, int group = -1);
    bool AdjustTetherLength(int tetherId, float deltaMeters);
    bool RemoveTether(int tetherId);
    void ClearTethersForActor(int actorIdx, bool reindexAfterRemove = false);
    int  ToggleTiesForActor(int actorIdx, int group = -1);
    TieStatusInfo GetTieStatusForActor(int actorIdx) const;
    int  ToggleLockGroupsForActor(int actorIdx, int group = -1);
    int  ToggleQuickTowRope(int actorIdx);
    int  ToggleHooksForActor(int actorIdx, int group = -1);
    // Upstream HOOK_LOCK / HOOK_UNLOCK requests: group -2 = autolock hooks, group <= -3 = exactly that (trigger) group
    int  LockHooksForActor(int actorIdx, int group);
    int  UnlockHooksForActor(int actorIdx, int group);
    std::vector<HookStatusInfo> GetHookInfosForActor(int actorIdx) const;
    std::vector<RopeCableVisual> GetActiveRopeCables() const;
    const std::vector<WorldTether>& GetTethers() const { return m_tethers; }
    const std::vector<ActiveHookLock>& GetHookLocks() const { return m_hook_locks; }

    // Live in-place repair step (called only when user enables Live Repair setting)
    bool RepairActorInPlaceStep(int actorIdx, float dtSec);

    void StepFrame(float frameDeltaSeconds);
    void StepExactSubsteps(int numSteps);
    void UpdateAllFlexBodiesParallel(const std::vector<FlexRenderOptions>& options = {});
    void ResetVehicle();
    void DisassembleActiveVehicle();
    void ExplodeActiveVehicle();
    float GetTerrainHeightAt(float x, float z) const;
    float GetSurfaceHeightAt(float x, float z, float maxCheckY = 1000.0f) const;
    bool SetActiveVehicleSpawnPoint(const Ogre::Vector3& worldPos, float yawRad);
    bool TeleportActiveVehicle(const Ogre::Vector3& worldPos, float yawRad, bool resetDamage = false);
    bool MoveActiveVehicleInPlace(const Ogre::Vector3& deltaPos, float deltaYawRad, bool levelUpright = false);

    void SetPaused(bool paused);
    struct SnapshotVehicle { std::string text, filename, section; };
    std::vector<uint8_t> SaveSnapshot(int playerCount);
    bool RestoreSnapshot(const std::vector<uint8_t>& bytes, const std::vector<SnapshotVehicle>& specs);

    int FullPhysicsActor() const;
    int SleepingCount() const;
    bool IsPaused() const { return m_world_paused; }

    int    GetActorCount() const { return static_cast<int>(m_actors.size()); }
    int    GetActiveActorIndex() const { return m_active_actor_idx; }
    bool   SetActiveActor(int idx);
    int    SwitchNextActor();
    Actor* GetActorAt(int idx);
    const Actor* GetActorAt(int idx) const;

    Actor* GetActor() { return GetActorAt(m_active_actor_idx); }
    const Actor* GetActor() const { return GetActorAt(m_active_actor_idx); }
    Collisions* GetCollisions() { return m_collisions.get(); }
    const Collisions* GetCollisions() const { return m_collisions.get(); }
    const ProvingGroundTerrain& GetTerrain() const { return m_terrain; }
    bool IsUsingCustomTerrain() const { return m_use_custom_terrain; }
    const Ogre::Vector3& GetTerrainStartPos() const { return m_terrain_start_pos; }

    // Deformable geometry builders from live soft-body state
    void BuildDeformableBodyTriangles(std::vector<RenderVertex>& outVerts, int actorIdx = -1, bool texturedOnly = false) const;
    void BuildDeformableWheelTriangles(std::vector<RenderVertex>& outVerts, int actorIdx = -1, bool skipMeshWheels = false) const;
    void BuildBeamSkeletonLines(std::vector<RenderLineVertex>& outLines, BeamOverlayMode mode, int actorIdx = -1) const;
    void BuildTerrainTriangles(std::vector<RenderVertex>& outVerts, float minX = 432.0f, float maxX = 592.0f, float minZ = 432.0f, float maxZ = 592.0f, float step = 2.0f) const;

    double GetPhysicsStepTimeMs() const { return m_physics_step_time_ms; }
    double GetSubstepTimeUs() const { return m_substep_time_us; }
    double GetLastSimulatedSeconds() const { return double(m_step_dt) * m_last_substep_count; }
    double GetClock() const { return m_clock; }      // seconds simulated since the start
    int    GetLastSubstepCount() const { return m_last_substep_count; }
    float  GetGravity() const { return m_gravity; }

    // Crash-Test Dummies (Rotation-Invariant Seated Dynamics + Solid Car Collision Ragdoll & 6-DOF Head-Cam)
    std::vector<VehicleSeatInfo> GetVehicleSeatsFor(int actorIdx) const;
    int  SpawnDummy(int actorIdx, int seatSlot, bool stayInCabin = true);
    bool RemoveDummy(int dummyId);
    void ClearDummiesForActor(int actorIdx, bool reindexAfterRemove = false);
    void ForgetGround(const ground_model_t* gone);
    bool SetDummyStayInCabin(int dummyId, bool stayInCabin);
    void SetVehicleDummiesStayInCabin(int actorIdx, bool stayInCabin);
    bool SetDummySeatOffset(int dummyId, const Ogre::Vector3& localOffset);
    /// Height, backrest angle and shift of the seat (x=right, y=up, z=fwd) when tuning changes it.
    bool SetDummyBody(int dummyId, float scale, float reclineDeg, const Ogre::Vector3& seatShift);
    /// What he wears against injuries. Injuries he has already stay as they are.
    bool SetDummyGear(int dummyId, const CrashDummy::Gear& gear);
    void ResetDummiesForActor(int actorIdx);
    const std::vector<CrashDummy>& GetDummies() const { return m_dummies; }

    // Number plates that were knocked off
    void AddLoosePlate(const LoosePlate& plate) { RemoveLoosePlate(plate.owner, plate.end); m_loose_plates.push_back(plate); }
    void RemoveLoosePlate(ActorInstanceID_t owner, int end);
    const LoosePlate* FindLoosePlate(ActorInstanceID_t owner, int end) const;
    const std::vector<LoosePlate>& GetLoosePlates() const { return m_loose_plates; }
    Snowmen& GetSnowmen() { return m_snowmen; }
    const Snowmen& GetSnowmen() const { return m_snowmen; }
    /// How fast snow melts outside the winter: 1 = a summer day.
    void SetWarmth(float warmth) { m_warmth = warmth; }
    /// Node numbers for the grabber: a corner of a loose plate instead of a node of its vehicle.
    static NodeNum_t PlateNode(int end, int corner) { return static_cast<NodeNum_t>(-100 - end * 4 - corner); }

    /// Diagnostics: test every triangle of every inter-actor pair on every step (no adaptive skipping).
    void SetFullInterChecks(bool on) { m_full_inter_checks = on; }
    bool GetFullInterChecks() const { return m_full_inter_checks; }
    /// Diagnostics: how many of `owner`'s collision triangles are currently being skipped
    /// against `other`'s nodes (-1 when the pair has no cache yet).
    int DebugPairSkippedTriangles(int owner, int other) const;

private:
    bool m_full_inter_checks = false;
    void SetupObstacles();
    void RebuildCollisions(const Ogre::Vector3& worldSize);
    void StartWorkerPool();
    void StopWorkerPool();
    void DispatchParallel(int count, const std::function<void(int)>& fn);
    std::unique_ptr<Actor> CreateGroundedActor(
        const std::string& truckText,
        const std::string& filename,
        float worldX,
        float worldZ,
        float yOffset,
        Ogre::Vector3& outSpawnPos);

    // Persistent multi-core worker pool (0 thread-creation cost per frame, 100% bit-exact physics!)
    static constexpr int MAX_WORKERS = 4;
    std::vector<std::thread> m_workers;
    std::mutex m_pool_mutex;
    std::condition_variable m_pool_cv;
    std::condition_variable m_pool_done_cv;
    const std::function<void(int)>* m_pool_fn_ptr = nullptr;
    int m_pool_task_count = 0;
    std::atomic<int> m_pool_next_task{0};
    std::atomic<int> m_pool_workers_remaining{0};
    uint64_t m_pool_gen = 0;
    bool m_pool_stop = false;

    void ClearCouplerLocksForActor(int actorIdx, bool reindexAfterRemove = false);
    void ClearHookLocksForActor(int actorIdx, bool reindexAfterRemove = false);
    void UpdateArmedCouplersAndTrailerSync();
    void UpdateAutoLockHooks(float frameDt);
    ActiveHookLock* FindHookLock(int actorIdx, int hookIdx);
    bool TryLockHook(int actorIdx, int hookIdx, bool manual);
    void UnlockHook(ActiveHookLock& lk, const Actor::HookDef& hd);
    void PruneIdleHookLocks();
    void CalcCouplerLocksForActors(const int* actorIds, int count);
    void CalcHooksForActors(const int* actorIds, int count);
    void CalcTethersForActors(const int* actorIds, int count);
    void CalcNodeGrabForceForActors(const int* actorIds, int count);
    void RefreshEffectiveStepDt();
    void WakeParkedActors();
    bool CanSkipParked(int index, float seconds);

    ProvingGroundTerrain m_terrain;
    HeightmapTerrain m_custom_terrain;
    bool m_use_custom_terrain = false;
    Ogre::Vector3 m_terrain_start_pos{ProvingGroundTerrain::SPAWN_X, 0.55f, ProvingGroundTerrain::SPAWN_Z};
    std::unique_ptr<Collisions> m_collisions;
    bool m_winter = false;
    Weather m_weather;
    std::vector<uint8_t> m_weather_noise;
    void FeelWeather(float batchTime);
    std::vector<std::unique_ptr<Actor>> m_actors;
    std::vector<Ogre::Vector3> m_actor_spawn_positions;
    std::vector<Ogre::Quaternion> m_actor_spawn_rotations;
    std::vector<CouplerLock> m_coupler_locks;
    std::vector<ActiveHookLock> m_hook_locks;
    std::vector<WorldTether> m_tethers;
    std::vector<CrashDummy> m_dummies;
    std::vector<LoosePlate> m_loose_plates;
    Snowmen m_snowmen;
    float m_warmth = 1.f;
    void StepSnowmen(float dt);
    void PushBySnow(int actorIdx);          // once per substep
    double m_clock = 0.0;
    LoosePlate* GrabbedPlate();
    int m_next_dummy_id = 1;
    double m_dummy_accumulator = 0.0;
    std::mutex m_net_impact_mutex;
    std::vector<PendingNetImpact> m_pending_net_impacts;
    std::vector<int> m_traffic_wake_events;
    std::mutex m_traffic_mutex;
    NodeGrabState m_node_grab;
    int m_next_tether_id = 1;
    int m_active_actor_idx = 0;
    bool m_world_paused = false;
    int m_next_actor_id = 1;

    std::string m_ground_models_text;
    std::string m_torque_models_text;
    std::string m_inertia_models_text;
    std::string m_pending_section_config;

    float m_step_dt = PHYSICS_DT;
    void RunSubsteps(int numSteps);
    float  m_gravity = DEFAULT_GRAVITY;
    bool   m_has_water = false;
    float  m_water_line = 0.0f;
    float  m_water_time = 0.0f;
    double m_accumulator = 0.0f;
    double m_physics_step_time_ms = 0.0;
    double m_substep_time_us = 0.0;
    int    m_last_substep_count = 0;
};

} // namespace RoR
