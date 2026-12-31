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

#include <atomic>
#include "OgreMathCompat.h"
#include "SimConstants.h"
#include "SimData.h"
#include "Differentials.h"
#include "Engine.h"
#include "FlexBody.h"
#include "PointColDetector.h"
#include "RoROccupants.h"
#include "RoRTruckCompat.h"
#include "RoRDashboardData.h"
#include "CmdKeyInertia.h"

#include <memory>
#include <string>
#include <unordered_map>
#include <vector>

namespace RoR {
class BodyDirt;
class BodyShell;
class Windscreen;

/// One wiper, from a line ;rixof_wiper of the .truck file.
struct WiperDef {
    Ogre::Vector3 pivot;                // as the nodes of the .truck file
    float arm = 0.4f, blade = 0.5f;     // m: pivot to the middle of the blade; the blade itself
    float park = 0.f, sweep = 90.f;     // degrees seen from the driver's seat: 0 points right, 90 up
    float tilt = 0.f;                   // degrees between the arm and the blade
    int   style = 0;                    // 0 = frame with claws, 1 = flat
};
/// ;rixof_windscreen, ;rixof_wiper and ;rixof_washer
struct WindscreenDef {
    std::string mesh;
    std::vector<WiperDef> wipers;
    struct Nozzle { Ogre::Vector3 at; bool hidden = false; };       // hidden: the vehicle shows its own, or none
    std::vector<Nozzle> nozzles;
    // ;rixof_stalks: levers behind the steering wheel that the game draws, for a cabin that has none
    int stalks = 0;                     // 0 = none, 1 = wipers, 2 = wipers and indicators
    bool stalkRods = false;             // thin rods with a knob
    float stalkDepth = 0.06f;           // m behind the middle of the rim
};
/// ;rixof_cut: the separate pieces of a mesh that lie wholly inside this box are left out, like wipers modelled into the body.
struct MeshCut {
    std::string mesh;
    Ogre::Vector3 lo, hi;               // as the nodes of the .truck file
};
/// ;rixof_brakes: explicit procedural glowing brake discs/drums (or hiding them) on any wheel, car, motorcycle, or mod.
struct BrakeDiscDef {
    int   target = -1;                  // -1 = all, -2 = front, -3 = rear, >= 0 explicit wheel index
    int   kind = 1;                     // 0 = none, 1 = disc, 2 = drum
    float radius = 0.0f;                // metres (0 = auto from wheel radius)
    float offset = 0.42f;               // 0..1 along hub axis (inner -> outer)
    float thickness = 0.0f;             // metres (0 = auto)
    int   caliper = -1;                 // -1 = auto, 0 = none, 1 = show caliper
};


class Collisions;
struct InterActorImpactAccum;
struct MechanismProbeResult;

// Render-only inputs copied before the workers start. No scene objects on workers.
struct FlexRenderOptions
{
    std::vector<uint8_t> hidden;
    float tolerance = 0.f;
    bool skip = false;
};

// Where the steering command comes from. Keyboard and Analog follow RoR's
// CalcHydros; Touch is a faster button response for mobile screen zones.
enum class SteerInput : uint8_t { Keyboard = 0, Analog = 1, Touch = 2 };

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
        const std::string& inertiaModelsText = "",
        const std::string& sectionConfig = "");

    bool LoadFromTruckFile(
        const std::string& filePath,
        const Ogre::Vector3& spawnPos,
        const Ogre::Quaternion& spawnRot = Ogre::Quaternion::IDENTITY,
        const std::string& torqueModelsText = "",
        const std::string& inertiaModelsText = "");

    void SetPhysicsStep(float dt, bool simplified = false);
    int  GetActiveBeamCount() const { return ar_num_beams; }
    bool ApplyRemoteImpactImpulse(const Ogre::Vector3& worldPos, const Ogre::Vector3& impulseWorld, float impactSpeed, float attackerMass);

    // Live Configurator Tuning (works in BOTH FULL 2000 Hz & LITE 120 Hz!)
    struct Handling
    {
        float frontGrip = 1.f, rearGrip = 1.f, steeringLock = 1.f, steeringReturn = 1.f;
        float brakeFront = .5f, finalDrive = 1.f;
        bool evUnlock = false;
    };
    void SetHandling(Handling values);
    Handling GetHandling() const { return m_handling; }
    /// `suspStiffMul` and `rideHeightMeters` set both axles at once; NaN leaves the suspension as it is.
    void SetTuning(float powerMul, float gripMul, float suspStiffMul, float rideHeightMeters);

    /// Suspension setup, [0] front, [1] rear; see RoRActorSuspension.cpp. Rates are multiples of stock.
    struct SuspensionTuning
    {
        float spring[2] = {1.f, 1.f};
        float bump[2] = {1.f, 1.f};      //!< damping when the wheel goes up; keeps its character when the spring changes
        float rebound[2] = {1.f, 1.f};
        float height[2] = {0.f, 0.f};    //!< metres
        float antiroll[2] = {0.f, 0.f};  //!< added anti-roll bar, 1 = as stiff as the stock springs
        bool  air = false;               //!< universal pneumatic air suspension installed
        float airTarget[4] = {0.f, 0.f, 0.f, 0.f}; //!< metres per corner: FL, FR, RL, RR
        bool isStock() const
        {
            if (air) return false;
            for (int a = 0; a < 2; ++a)
                if (spring[a] != 1.f || bump[a] != 1.f || rebound[a] != 1.f || height[a] != 0.f || antiroll[a] != 0.f) return false;
            return true;
        }
    };
    struct SuspensionSpring
    {
        int beam = -1, corner = -1;
        float stretch = 0.f;             //!< change of length under the vehicle's weight, negative = pressed together
        float energy = 0.f, share = 0.f; //!< share of the corner's springing
        bool shock = false;
        float k = 0.f, d = 0.f, L = 0.f; //!< stock values
        float shortbound = 0.f, longbound = 0.f;
        bool progressive = false;
        shock_t base;
    };
    struct SuspensionCorner
    {
        Ogre::Vector3 at = Ogre::Vector3::ZERO;
        int hubs[2] = {-1, -1};
        std::vector<int> wheels, more;
        float along = 0.f, side = 0.f, load = 0.f; //!< load in N
        float sag = 0.f;                 //!< how far the weight presses the springs in, metres at the wheel
        int axle = 0, pair = -1, springs = 0;
        float roll = 0.f;
    };
    struct SuspensionAxle
    {
        int corners = 0, pairs = 0;
        float frequency = 0.f, sag = 0.f, bump = 0.f, rebound = 0.f; //!< as tuned: Hz, metres, damping ratios
    };
    void SetSuspension(SuspensionTuning t);
    void SetAirSuspension(bool enabled, const float* targets4 = nullptr);
    void PushDown(float speed);
    const SuspensionTuning& GetSuspension() const { return m_susp.tuning; }
    float GetAirTankPsi() const { return m_susp.airTankPsi; }
    bool  IsAirCompressorOn() const { return m_susp.airCompressorOn; }
    float GetAirVentRate() const { return m_susp.airVentRate; }
    float GetAirCornerHeight(int slot) const { return (slot >= 0 && slot < 4) ? m_susp.airHeight[slot] : 0.0f; }
    float GetAirCornerPsi(int slot) const;
    void SettleSuspension(); //!< the height is there at once, for a vehicle put in place as it stood
    void AnalyzeSuspension();
    SuspensionAxle GetSuspensionAxle(int axle) const;
    const std::vector<SuspensionCorner>& GetSuspensionCorners() const { return m_susp.corners; }
    float GetWheelCompression(const SuspensionCorner& corner) const; //!< metres from rest, + = wheel up
    float GetSuspensionShockShare() const { return m_susp.shockShare; }
    int GetSuspensionIterations() const { return m_susp.iterations; }
    size_t GetSuspensionSpringCount() const { return m_susp.springs.size(); }
    float GetTunePowerMul() const { return m_tune_power_mul; }
    float GetTuneGripMul() const { return m_tune_grip_mul; }
    float GetTuneSuspMul() const { return m_tune_susp_mul; }
    float GetTuneRideHeight() const { return m_tune_ride_height; }

    /// Two-wheelers, see RoRActorBike.cpp.
    struct BikeState
    {
        bool on = false, fallen = false, lifting = false;
        int front = 0, rear = 1;                    // wheel indices
        float maxLean = 0.785f, wheelbase = 1.3f, axleSign = 1.0f;
        float topple = 40.0f;                       // how fast it tips over: height of the mass / radius of gyration^2
        float steerMax = 0.60f;                     // angle of the front wheel at full lock, rad
        float baseSteerMax = 0.60f;                 // initial steerMax for clean SoftReset
        float lean = 0.0f, leanRate = 0.0f, target = 0.0f, yawRate = 0.0f, steer = 0.0f, wait = 0.0f, air = 0.0f, trim = 0.0f, deeper = 0.0f, input = 0.0f, slowYaw = 0.0f;
        float wheelieCmd = 0.0f, pitch = 0.0f, pitchRate = 0.0f;
        float hold = 0.785f;                        // the lean the ground has carried lately
        int head[2] = {-1, -1};                     // the steering axis, see BarsShown
        std::vector<int> bars;                      // nodes that turn with the bars, the front wheel too
        bool shown = false;
    };
    const BikeState& GetBike() const { return m_bike; }
    void SetBikeWheelie(float cmd) { m_bike.wheelieCmd = Ogre::Math::Clamp(cmd, -1.0f, 1.0f); }
    bool IsOpenCockpit() const { return ar_open_cockpit; }
    // A leaning bike turns on a few degrees of its front wheel, too few to be seen. While this lives the bars, the fork and the
    // front wheel stand turned further, by a share of the lean: for the drawing only, the physics never sees it. It follows
    // from the pose alone, so the replay shows the same.
    class BarsShown
    {
    public:
        explicit BarsShown(Actor* a);
        ~BarsShown();
        BarsShown(BarsShown&& o) noexcept : m_actor(o.m_actor), m_was(std::move(o.m_was)) { o.m_actor = nullptr; }
        BarsShown(const BarsShown&) = delete;
        BarsShown& operator=(const BarsShown&) = delete;
    private:
        Actor* m_actor = nullptr;
        std::vector<Ogre::Vector3> m_was;
    };

    // Universal Interactive Hinged Panels (Hood, Trunk, Doors) in BOTH FULL, LITE & Multiplayer!
    struct InteractivePartInfo
    {
        std::string id;
        std::string label;
        Ogre::Vector3 worldPos = Ogre::Vector3::ZERO;
        bool isOpen = false;
        bool isCommand = false;
        int cmdShortKey = 0;
        int cmdLongKey = 0;
    };
    std::vector<InteractivePartInfo> GetInteractiveParts() const;
    /// "door_left: a.mesh, b*": the named meshes belong to this part whatever they are called.
    void AddPartZone(const std::string& spec);
    /// Part (PanelPartState::Kind) set by the truck file for this mesh, or -1 to guess it from the name.
    int GetPartZone(const std::string& meshName) const;
    bool HasMovingParts() const;
    bool ToggleInteractivePart(const std::string& partId);
    void SetPanelOpenMask(uint8_t mask);
    uint8_t GetPanelOpenMask() const { return m_panel_open_mask; }
    void SetHiddenFlexMask(uint64_t mask) { m_hidden_flex_mask = mask; }
    uint64_t GetHiddenFlexMask() const { return m_hidden_flex_mask; }

    // Multiplayer soft-body network sync (RoRnet half-float node compression + proxy fallback)
    void SetNetworked(bool networked);
    bool IsNetworked() const { return ar_state == ActorState::NETWORKED_OK; }
    bool IsNetworkProxyMode() const { return m_net_proxy_mode; }
    bool IsNetworkPaused() const { return m_net_peer_paused; }
    int  GetNetNonTyreNodeCount() const;
    std::vector<uint8_t> PackNetworkState(uint32_t timestampMs, bool compact = false, bool paused = false) const;
    bool PushNetworkState(const uint8_t* data, size_t size, double localNowMs);
    void UpdateNetworkInterpolation(double localNowMs);

    // Traffic (AI cars, RoRTraffic.cpp). A traffic car drives KINEMATICALLY: the game moves a
    // rigid copy of its settled shape along a path (NETWORKED_OK state, so local vehicles hit it
    // like any remote car and nothing is simulated for it). When something hits it, it wakes up
    // as a normal LOCAL_SIMULATED soft body and crashes for real.
    struct TrafficWheel
    {
        Ogre::Vector3 center;          // body frame
        Ogre::Vector3 axis;            // body frame, unit, pointing to body +x
        float radius = 0.3f;
        bool front = false;
        std::vector<int> nodes;        // wheel tread + rim node indices (spin + steer)
        std::vector<Ogre::Vector3> rel; // node - center, body frame
        std::vector<int> axisNodes;    // wheel hub/axis node indices (steer only, no spin)
        std::vector<Ogre::Vector3> axisRel;
    };
    struct TrafficShape
    {
        bool ready = false;
        std::vector<Ogre::Vector3> local;   // every node, body frame (x right, y up, z forward)
        std::vector<char> isWheelNode;
        std::vector<TrafficWheel> wheels;
        float groundOffset = 0.4f;          // body origin height above the ground plane
        float halfWheelbase = 1.2f;
        float halfTrack = 0.75f;
        float wheelbase = 2.4f;
    };
    // Owned by the world's batch scheduler, independent of user pause and AI freezing.
    struct ParkState {
        float quietSeconds = 0.f;
        float supportY = 0.f;
        Ogre::Vector3 anchor = Ogre::Vector3::ZERO;
        bool sleeping = false;
    } parked;
    void WakeParked() { parked = {}; }
    bool m_restored_pose = false;
    bool m_traffic = false;          // spawned by the traffic system
    bool m_traffic_ghost = false;    // no collisions with other vehicles at all
    bool m_traffic_wake_pending = false;
    TrafficShape m_traffic_shape;
    float m_traffic_wheel_angle = 0.0f;
    Ogre::Vector3 m_traffic_up = Ogre::Vector3::UNIT_Y;
    float m_traffic_y = 0.0f;
    bool m_traffic_pose_valid = false;
    bool CaptureTrafficShape();
    void ApplyTrafficPose(const Ogre::Vector3& origin, const Ogre::Vector3& right, const Ogre::Vector3& up,
                          const Ogre::Vector3& fwd, const Ogre::Vector3& vel, float steerRad, float wheelOmega, float dt);
    void TrafficWake();
    void StepPhysics(Collisions* collisions, float gravity, bool doUpdate, int num_steps, bool hasWater = false, float waterLine = 0.0f, float waterTime = 0.0f);
    void ResetPosition(const Ogre::Vector3& spawnPos, const Ogre::Quaternion& spawnRot = Ogre::Quaternion::IDENTITY);
    void SoftReset();
    void Disassemble();
    void Explode();
    void ApplyExternalBlastImpulse(const Ogre::Vector3& blastOrigin, float blastRadius = 16.0f, float blastStrength = 26.0f);
    std::string GetDrivetrainString() const;
    void LoadFlexBodyMeshes(const std::unordered_map<std::string, std::vector<uint8_t>>& meshBuffers);
    void UpdateFlexBodies(const FlexRenderOptions* options = nullptr);
    bool HasFlexBodies() const { return !ar_flexbodies.empty() || !ar_wheel_visuals.empty() || !ar_prop_defs.empty(); }
    bool HasEngine() const { return ar_engine != nullptr; }

    // Control inputs
    void SetThrottle(float throttle);
    void SetBrake(float brake);
    void SetSteering(float steer, SteerInput src = SteerInput::Keyboard);
    void SetParkingBrake(bool engaged);
    void ToggleParkingBrake();
    void SetReverse(bool reverse);
    void ToggleReverse();
    void ShiftGearUp();
    void ShiftGearDown();
    void ToggleGearboxMode();
    bool CanToggleTransferMode() const;
    bool CanToggleTransferRange() const;
    void ToggleTransferMode();
    void ToggleTransferRange();
    int GetInterAxleCount() const; // Excludes the transfer case coupling.
    void CycleDifferentials(bool between_axles);
    void SetCommandInput(int cmdIndex, float val);
    void ToggleCommandPair(int shortKey, int longKey);
    void TearOffPanelForBeam(int cmdBeamIdx);
    int  GetHeadlightModeCount() const;
    void SetHeadlights(bool on)
    {
        const int maxMode = std::max(1, GetHeadlightModeCount());
        ar_headlight_mode = on ? std::clamp(std::max(1, ar_headlight_mode), 1, maxMode) : 0;
        ar_headlights_on = (ar_headlight_mode > 0);
    }
    void ToggleHeadlights() { SetHeadlights(!ar_headlights_on); }
    bool AreHeadlightsOn() const { return ar_headlights_on; }
    void SetHeadlightMode(int mode)
    {
        const int maxMode = std::max(1, GetHeadlightModeCount());
        ar_headlight_mode = std::clamp(mode, 0, maxMode);
        ar_headlights_on = (ar_headlight_mode > 0);
    }
    void CycleHeadlightMode()
    {
        const int maxMode = std::max(1, GetHeadlightModeCount());
        SetHeadlightMode((ar_headlight_mode + 1) % (maxMode + 1));
    }
    int  GetHeadlightMode() const { return ar_headlight_mode; }
    void SetRadioLoad(bool on) { ar_radio_load_on = on; }
    bool IsRadioLoadOn() const { return ar_radio_load_on; }
    void SetFogLights(bool on) { ar_fog_lights_on = on; }
    void ToggleFogLights() { ar_fog_lights_on = !ar_fog_lights_on; }
    bool AreFogLightsOn() const { return ar_fog_lights_on; }
    void SetBeacons(bool on) { ar_beacons_on = on; }
    void ToggleBeacons() { ar_beacons_on = !ar_beacons_on; }
    bool AreBeaconsOn() const { return ar_beacons_on; }

    // Tyre Pressure (10..100 PSI), Cruise Control & Live In-Place Repair
    void  SetTyrePressure(float psi);
    void  SetWheelTyrePressure(int wheelIdx, float psi);
    void  ApplyWheelTyrePressures();
    void  AdjustTyrePressure(float deltaPsi);
    float GetTyrePressure() const { return ar_tyre_pressure; }
    /// Tyre compound for all tyre nodes (TyreKind). Running gear: 0 none (sled / dozer blade),
    /// 1 wheels, 2 tracks (many small road wheels) - compounds only apply to wheels.
    void  SetTyreKind(int kind);
    int   GetTyreKind() const { return m_tyre_kind; }
    int   GetRunningGear() const;

    void  ToggleCruiseControl();
    void  SetCruiseControl(bool enabled, float targetSpeedMs = -1.0f);
    void  AdjustCruiseSpeed(float deltaMs);
    // ---- Flares (upstream Actor::updateFlareStates) & dashboard inputs (upstream Actor::updateDashBoards)
    enum class UserFlareRole { MAIN_LOW, MAIN_HIGH, FOG, BEACON };
    bool  HasFrontHeadlightFlares() const;
    /// Rixof mapping of 'u' (custom light) flares onto the light toggles the player actually has.
    UserFlareRole ClassifyUserFlare(size_t flareIdx, bool hasMainF) const;
    bool  HasIceEngine() const { return ar_engine && !ar_engine->isElectric(); }
    bool  HasElectricMotor() const { return ar_engine && ar_engine->isElectric(); }
    bool  HasBattery() const { return ar_engine != nullptr; }
    bool  IsDieselEngine() const
    {
        if (!HasIceEngine() || m_bike.on) return false;
        const char et = ar_engine->getEngineType();
        return (et == 't' || et == 'd' || ar_total_mass >= 3500.0f || ar_engine->getShiftUpRPM() < 3600.0f);
    }
    bool  HasPneumaticTyres() const
    {
        if (ar_num_wheels <= 0) return false;
        for (int i = 0; i < ar_num_wheels; ++i)
            if (ar_wheels[i].wh_radius >= 0.12f) return true;
        return false;
    }
    bool  HasHydraulicBrakes() const { return HasPneumaticTyres() && ar_brake_force >= 150.0f; }
    bool  HasEffectiveParkingBrake() const { return ar_parking_brake && !ar_handbrake_cable_snapped; }
    bool  SupportsAirSuspension() const
    {
        return !m_bike.on && HasPneumaticTyres() && ar_num_wheels >= 4 && !m_susp.springs.empty() && ar_total_mass >= 250.0f;
    }
    bool  HasLightPower() const
    {
        if (ar_exploded) return false;
        if (!ar_engine) return ar_trailer_has_power;
        if (!HasIgnitionContact()) return false;
        if (!ar_battery_dead && ar_battery_charge > 0.02f) return true;
        // Running ICE alternator still powers electrics while the engine spins (never on EVs!)
        return !ar_engine->isElectric() && ar_engine->isRunning() && ar_engine_damage < 0.85f;
    }
    /// Whether the flare's switch is on (before blinking and inertia).
    bool  IsFlareBaseLit(size_t flareIdx, bool hasMainF) const;
    /// 0..1 light output after blinking and flares3 inertia; refreshed every physics frame.
    float LampClarity(size_t flareIdx) const { return flareIdx < ar_flare_rt.size() ? ar_flare_rt[flareIdx].clarity : 1.f; }
    void  CleanDirt();                          // of the windscreen too
    float GetFlareIntensity(size_t flareIdx) const
    {
        return flareIdx < ar_flare_rt.size() ? ar_flare_rt[flareIdx].intensity : 0.f;
    }
    void  InitFlareRuntime();
    void  UpdateFlareRuntime(float dt);
    void  UpdateDashboardData(float dt);
    void  ResetOdometerUser() { m_odometer_user = 0.0; }

    void  ToggleCustomParticles() { ar_cparticles_active = !ar_cparticles_active; }
    void  SetCustomParticles(bool on) { ar_cparticles_active = on; }
    bool  AreCustomParticlesActive() const { return ar_cparticles_active; }
    bool  IsCruiseControlActive() const { return ar_cc_enabled; }
    float GetCruiseControlSpeedKmh() const { return ar_cc_target_speed_ms * 3.6f; }
    float CruiseMinSpeedMs() const;
    float CruiseMaxSpeedMs() const;
    bool  HasSpeedLimiter() const { return ar_sl_enabled; }
    float GetSpeedLimitKmh() const { return ar_sl_enabled ? ar_sl_speed_limit_ms * 3.6f : 0.0f; }
    float EstimateTopSpeedKmh() const; //!< on a level road, from the gearing, the torque curve and the drag; 0 = nothing drives it

    bool      RepairInPlaceStep(float dtSec);
    NodeNum_t FindNearestNodeTo(const Ogre::Vector3& worldPos, float maxDist, bool excludeTyres = true) const;
    NodeNum_t FindFrontOrRearTowNode(bool rear) const;

    // Turn signals & hazards: 0=OFF, 1=LEFT, 2=RIGHT, 3=HAZARDS
    void SetBlinkerMode(int mode)
    {
        int m = (mode >= 0 && mode <= 3) ? mode : 0;
        if (m != ar_blinker_mode)
        {
            ar_blinker_mode = m;
            ar_blinker_timer = 0.0f;
            ar_blinker_phase = (m != 0);
        }
    }
    void ToggleBlinkerMode(int mode)
    {
        SetBlinkerMode((ar_blinker_mode == mode) ? 0 : mode);
    }
    int  GetBlinkerMode() const { return ar_blinker_mode; }
    bool GetBlinkerPhase() const { return ar_blinker_phase; }

    void SetEngineRunning(bool on)
    {
        if (!ar_engine) return;
        if (on)
        {
            if (ar_battery_dead || GetBatteryCrankFactor() <= 0.05f || ar_exploded)
                return;
            ar_engine->startEngine();
        }
        else
            ar_engine->offStart();
    }
    void StopEngineKeepPower()
    {
        if (!ar_engine || ar_diesel_runaway) return;
        ar_engine->stopEngine();
        ar_engine->setStarter(false);
        ar_engine->setRPM(0.0f);
    }
    void SetIgnitionContact(bool on)
    {
        if (!ar_engine) return;
        ar_engine->setContact(on);
        if (!on)
        {
            ar_blinker_mode = 0;
            ar_blinker_phase = false;
        }
    }
    bool HasIgnitionContact() const
    {
        return ar_engine ? ar_engine->hasContact() : false;
    }
    void SetStarter(bool on)
    {
        if (ar_engine) ar_engine->setStarter(on);
    }
    bool IsStarterActive() const
    {
        return ar_engine ? ar_engine->isStarterActive() : false;
    }
    bool IsEngineRunning() const
    {
        return ar_engine ? (ar_engine->isRunning() && (ar_engine->hasContact() || ar_engine->isRunaway())) : false;
    }
    void SetClutch(float val)
    {
        if (ar_engine) ar_engine->setManualClutch(val);
    }
    float GetClutch() const
    {
        return ar_engine ? ar_engine->getClutch() : 1.0f;
    }
    bool IsParkingBrakeOn() const
    {
        return ar_parking_brake;
    }

    struct PropAnimDef
    {
        float factor = 0.0f;
        float lowerLimit = 0.0f;
        float upperLimit = 0.0f;
        std::string source; // permanent, steeringwheel, speedo, tacho, accel, brakes, parking, clutch, shifterman1, shifterman2, shifterlin, autoshifterlin, shifterseq, signalstalk, ignition
        std::string mode;   // x-rotation, y-rotation, z-rotation, x-offset, y-offset, z-offset
        mutable float smoothVal = 0.0f;
        mutable bool  smoothInit = false;
        mutable int   prevGear = 0;
        mutable float shiftTimer = 0.0f;
        std::string eventName;   // source:event -> upper-case input event name (e.g. COMMANDS_05)
        int eventCmdKey = -1;    // command key for COMMANDS_NN events, -1 = other event
    };

    struct CommandBeamRef
    {
        int beamIdx = -1;
        float shortBound = 1.0f;
        float longBound = 1.0f;
        bool swapped = false;
    };

    struct CommandPairInfo
    {
        int shortKey = 0;
        int longKey = 0;
        std::string description;
        bool is1Press = false;
        bool contractFromRest = false;
        bool isRotator = false;
        int rotatorIndex = -1;
        float shortBound = 1.0f;
        float longBound = 1.0f;
        std::vector<int> beamIndices;
        std::vector<CommandBeamRef> beamRefs;
        // Metadata for adaptive mechanism menus (computed at load)
        std::string rawDescription;      // description field exactly as in commands2/rotators2
        std::string motion = "mixed";    // vertical | lateral | longitudinal | rotation | mixed
        int group = -1;                  // pairs sharing nodes share a group index
        float lengthMin = 0.0f;          // metres (beam length range; 0 for rotators)
        float lengthMax = 0.0f;
    };

    struct SlideNodeDef
    {
        NodeNum_t slideNode = NODENUM_INVALID;
        std::vector<NodeNum_t> railNodes;
        float spring = 9000000.0f;
        float breakForce = 0.0f;
        bool broken = false;
    };

    struct FlareDef
    {
        NodeNum_t refNode = NODENUM_INVALID;
        NodeNum_t xNode = NODENUM_INVALID;
        NodeNum_t yNode = NODENUM_INVALID;
        float offsetX = 0.0f;
        float offsetY = 0.0f;
        float offsetZ = 0.0f;
        // Upstream flare types: f=headlight t=tail h=high beam g=fog s=sidelight b=brake R=reverse
        // l/r=blinkers u=user (custom light) d=dashboard-linked
        char type = 'f';
        int controlNumber = -1;
        float size = 0.3f;
        std::string material;
        int blinkDelayMs = -2;      // -2 = default (blinkers 0.5 s, others steady), -1 = 0.5 s, 0 = steady, >0 = ms
        std::string dashLinkName;   // type 'd': dashboard input name (e.g. "parkingbrake", or a custom input)
        int dashLink = -1;          // resolved DashboardData link ID; -1 = invalid -> never lit (upstream disables it)
        bool isFlares3 = false;     // 'flares3': uses SimpleInertia (set_inertia_defaults) for bulb fade
    };

    // Per-flare runtime state (upstream flare_t blink/intensity part), parallel to ar_flares.
    struct FlareRuntime
    {
        float blinkDelay = 0.f;     // seconds; 0 = steady
        float blinkTimer = 0.f;
        bool  blinkState = true;
        bool  usesGlobalBlinkPhase = false; // l/r with default delay follow the shared blinker phase (hazards in sync)
        bool  usesInertia = false;
        SimpleInertia inertia;
        float intensity = 0.f;      // 0..1, what renderers should multiply light output by
        float clarity = 1.f;        // how much of it gets through the mud and snow on the lens (BodyDirt::ShadeLamps)
    };

    struct CouplerDef
    {
        NodeNum_t nodeA = NODENUM_INVALID;
        NodeNum_t nodeB = NODENUM_INVALID; // Optional 2nd node for symmetric midpoint hitch (e.g. rear towbar)
        std::string label;
        bool isHook = true;
        bool isPin = true;
        float lockRange = 1.65f;
    };

    struct ExhaustDef
    {
        NodeNum_t emitterNode = NODENUM_INVALID;
        NodeNum_t directionNode = NODENUM_INVALID;
        std::string materialName;
        bool isOldFormat = false;
    };

    struct TieDef
    {
        NodeNum_t rootNode = NODENUM_INVALID;
        float maxReachLength = 3.0f;
        float autoShrinkRate = 0.0f;
        float minLength = 0.0f;
        float maxLength = 1.0f;
        float maxStress = 100000.0f;
        int group = -1;
        bool invisible = false;
        // upstream ActorSpawner::ProcessTie: the tie beam uses the active set_beam_defaults
        float beamSpring = 9000000.0f;
        float beamDamp = 12000.0f;
        float beamBreak = 1000000.0f;
    };

    struct RopeDef
    {
        NodeNum_t nodeA = NODENUM_INVALID;
        NodeNum_t nodeB = NODENUM_INVALID;
        bool invisible = false;
    };

    struct HookDef
    {
        NodeNum_t node = NODENUM_INVALID;
        float lockRange = 0.4f;
        float speedCoef = 1.0f;
        float maxForce = 10000000.0f;
        int hookGroup = -1;
        int lockGroup = -1;
        float minLength = 0.0f;
        float timerPreset = 5.0f;
        bool selfLock = false;
        bool autoLock = false;
        bool noDisable = false;
        bool noRope = false;
        bool visible = true;
        bool fromHooksSection = false;
    };

    struct RopableDef
    {
        NodeNum_t node = NODENUM_INVALID;
        int group = -1;
        bool multilock = false;
    };

    struct LockGroupEntry
    {
        int group = -1;
        NodeNum_t node = NODENUM_INVALID;
    };

    struct TriggerDef
    {
        NodeNum_t nodeA = NODENUM_INVALID;
        NodeNum_t nodeB = NODENUM_INVALID;
        float contractionLimit = 0.9f;
        float expansionLimit = 1.1f;
        int shortBoundKey = 0;
        int longBoundKey = 0;
        bool engineTrigger = false;
        bool hookToggle = false;  // 'h' or 'H'
        bool hookUnlock = false;  // 'h': unlocks hook group <short/long action> when the bound is passed
        bool hookLock = false;    // 'H': locks hook group <short/long action> when the bound is passed
        bool blocker = false;
        bool autoLock = false;
        float boundaryTimer = 0.0f;
        bool triggered = false;
    };

    // Hook lock/unlock requested by 'H'/'h' triggers (upstream MSG_SIM_ACTOR_LINKING_REQUESTED HOOK_LOCK/UNLOCK)
    struct PendingHookRequest
    {
        int group = -1;
        bool lock = false;
        bool operator==(const PendingHookRequest& o) const { return group == o.group && lock == o.lock; }
    };
    std::vector<PendingHookRequest> m_pending_hook_requests;

    // 'animators' entry (upstream ActorSpawner::ProcessAnimator). The animation itself runs as an
    // ar_hydros entry with hb_anim_flags (Actor::CalcAnimators); this keeps the definition for tools/UI.
    struct AnimatorDef
    {
        NodeNum_t nodeA = NODENUM_INVALID;
        NodeNum_t nodeB = NODENUM_INVALID;
        float rate = 1.0f;          // lengthening factor (hydro speed)
        float shortLimit = 0.99999f; // beam shortbound
        float longLimit = 1000000.0f; // beam longbound
        BitMask_t animFlags = 0;    // ANIM_FLAG_*
        float animParam = 0.f;      // shifter / altimeter variant or aero engine index
        int beamIndex = -1;
        float refLength = 1.0f;
    };

    struct SoundSourceDef
    {
        NodeNum_t node = NODENUM_INVALID;
        std::string scriptName;
        int mode = -2; // -2=always, -1=exterior, >=0=cinecam index
    };

    struct SparkEvent
    {
        Ogre::Vector3 pos{0.0f, 0.0f, 0.0f};
        Ogre::Vector3 vel{0.0f, 0.0f, 0.0f};
        float intensity = 0.0f;
        uint8_t kind = 0; // 0=metal scrape+sparks, 1=paint/plastic impact chips, 2=glass shatter+paint
    };

    struct VideoCameraDef
    {
        NodeNum_t refNode = NODENUM_INVALID;
        NodeNum_t xNode = NODENUM_INVALID;
        NodeNum_t yNode = NODENUM_INVALID;
        NodeNum_t altRefNode = NODENUM_INVALID;
        NodeNum_t altOrientNode = NODENUM_INVALID;
        Ogre::Vector3 offset{0.0f, 0.0f, 0.0f};
        Ogre::Vector3 rotDeg{0.0f, 0.0f, 0.0f};
        float fov = 60.0f;
        int texWidth = 256;
        int texHeight = 256;
        float minClip = 0.1f;
        float maxClip = 120.0f;
        int role = -1; // -1 = mirror (flipped), 0 = normal camera, 1 = mirror
        int mode = -2; // -2 = always, -1 = exterior, >=0 = cinecam index
        std::string materialName;
    };

    Ogre::Vector3 GetCouplerWorldPos(int idx) const;
    Ogre::Vector3 GetCouplerVelocity(int idx) const;
    float         GetCouplerEffectiveMass(int idx) const;
    void          AddCouplerForce(int idx, const Ogre::Vector3& force);

    float ComputeCommandPairProgress(const CommandPairInfo& cp) const;
    int   GetCommandPairMovingDir(const CommandPairInfo& cp) const;

    float GetMinGroundContactHeight() const; // upstream getMinHeight(skip_virtual_nodes=true)
    Ogre::Vector3 ComputeSpawnPosForTarget(const Ogre::Vector3& targetGroundPos, const Ogre::Quaternion& targetRot) const;
    void  TranslateAndRotateInPlace(const Ogre::Vector3& deltaPos, float deltaYawRad, bool levelUpright = false);
    void  TeleportTo(const Ogre::Vector3& targetGroundPos, float targetYawRad, bool resetDamage = false);

    // State & telemetry queries
    Ogre::Vector3 GetPosition() const { return m_avg_node_position; }
    // The replay poses the nodes for a picture and puts everything back.
    void PoseAt(const Ogre::Vector3& position) { m_avg_node_position = position; }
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
    bool  RequiresFullPhysics() const
    {
        if (ar_driveable == MACHINE || !ar_ropes.empty() || ar_has_rope_beams || ar_num_rotators > 0)
            return true;
        // Wheelless cargo props (.load pallets, crates, bags) are tiny (8-40 nodes) and need exact soft-body triangle collisions!
        if (ar_driveable == NOT_DRIVEABLE && ar_num_wheels == 0 && ar_num_nodes <= 64)
            return true;
        for (const auto& h : ar_hooks)
            if (h.fromHooksSection)
                return true;
        return false;
    }
    void  RecalculateNodeMasses();
    void  CalculateAveragePosition();
    void  UpdateBoundingBoxes();
    // Upstream `collisionboxes`: per-box AABBs used to cull actor-actor collision pairs
    // (ActorManager::CheckActorCollAabbIntersect). Boxes are refreshed on demand.
    bool  HasCollisionBoxes() const { return !ar_collision_box_nodes.empty(); }
    void  UpdateCollisionBoundingBoxes();
    static bool CheckCollAabbIntersect(Actor& a, Actor& b);
    // End of LoadFromTruckText: collision box node lists, command-pair metadata, report notes.
    void  FinalizeTruckMetadata(int numCollisionBoxes);
    // Spawn-pose actor frame (up = spawn up, fwd = camera forward / longest extent), as used by the 'motion' hints.
    void  ComputeSpawnFrame(Ogre::Vector3& up, Ogre::Vector3& fwd) const;

    // Kinematic direction probe of every command pair (MechanismProbe.h). Computed lazily on first use from an
    // off-world copy loaded from the same truck text; never touches this actor. Empty pairs when unavailable.
    const MechanismProbeResult& GetMechanismProbe() const;
    bool  HasMechanismProbe() const { return m_mech_probe != nullptr; }

    float GetSlipAngleDeg() const;
    // Driving aids. A vehicle whose author gave it none gets standard ones when they are switched on.
    bool  CanToggleTractionControl() const { return ar_engine && ar_num_wheels > 0 && !tc_notoggle; }
    bool  CanToggleAntiLockBrake() const { return ar_num_wheels > 0 && !alb_notoggle; }
    void  ToggleTractionControl();
    void  ToggleAntiLockBrake();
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
    std::string       ar_cab_material;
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
    std::vector<uint8_t>       ar_initial_node_no_ground_contact;
    Ogre::Vector3              ar_dirt_axis = Ogre::Vector3(1, 0, 0);   // the way it points in ar_initial_node_positions, level
    std::shared_ptr<BodyDirt>  ar_dirt;                                // mud and snow on it; none until it gets dirty
    std::shared_ptr<const BodyShell> ar_shell;                         // which places are open to the outside; none for traffic and without meshes
    float                      ar_dirt_wait = 0.f;
    float                      ar_wash = 0.f;                          // s: how long the car wash still sprays it
    WindscreenDef              ar_windscreen_def;
    WindscreenDef              ar_rear_windscreen_def;
    std::vector<MeshCut>       ar_mesh_cuts;
    std::vector<BrakeDiscDef>  ar_brake_disc_defs;
    struct { int mode = 0; float phase = 0.f; std::vector<uint8_t> cells; } ar_windscreen_kept;     // of a saved world, until the meshes are there
    std::shared_ptr<Windscreen> ar_windscreen;                         // drops, dirt and wipers on it; none without the line in the .truck file
    std::shared_ptr<Windscreen> ar_rear_windscreen;                    // optional rear hatch/tailgate windscreen & rear wiper (;rixof_rear_windscreen / ;rixof_rear_wiper)
    bool                       ar_windy = false;                       // wind blows and it stands or drives in it
    Ogre::Vector3              ar_wind_push = Ogre::Vector3::ZERO;     // N per node, on top of the drag of its own speed
    Ogre::Vector3              ar_body_size = Ogre::Vector3::ZERO;     // length, height, width; 0 = not measured yet
    bool                       ar_open_cockpit = false;                // true for motorcycles (;rixof_bike) & open-top vehicles (;rixof_open_cockpit)
    float                      ar_open_sky = 1.f;                      // 0 = under a roof: no rain, hardly any wind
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
    std::vector<float>         ar_beams_diameter;
    std::vector<bool>          ar_beams_visual_cable;
    bool                       ar_has_visual_cables = false;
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
    int                        m_tyre_kind = 0;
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
    float                      tc_pulse_time = 1.0f / 1800.0f;
    float                      tc_ratio = 2.5f;
    float                      tc_wheelslip_constant = 0.25f;
    float                      ar_mud_tyres = 1.f;            // `;rixof_mud_tyres`: grip of the tread in mud, 1 = a road tyre
    bool                       m_start_4wd = false; // a part-time 4x4 that is spawned with its second axle on (;rixof_start_4wd)
    float                      ar_side_slide[3] = { 0.f, 0.f, 0.f }; // a wheel dragged sideways loses grip: from (m/s), to (m/s), the share lost
    float                      tc_slip_floor = 0.f;           // m/s added to both speeds when the truck file sets its own slip limit
    bool                       tc_notoggle = false;
    bool                       m_tractioncontrol = false;

    bool                       alb_mode = false;
    bool                       alb_pulse_state = false;
    float                      alb_timer = 0.0f;
    float                      alb_pulse_time = 0.0005f;
    float                      alb_minspeed = 0.0f;
    float                      alb_ratio = 1.0f;
    bool                       alb_notoggle = false;
    bool                       m_antilockbrake = false;

    // Hydros & Steering
    std::vector<hydrobeam_t>   ar_hydros;
    float                      ar_hydro_dir_command = 0.0f;
    float                      ar_hydro_dir_state = 0.0f;
    float                      ar_hydro_dir_wheel_display = 0.0f;
    // Effective source of the last command. Partial deflection is always Analog.
    SteerInput                 ar_steer_input = SteerInput::Keyboard;
    // True for button sources (Keyboard, Touch); derived from ar_steer_input.
    bool                       ar_hydro_speed_coupling_active = true;
    bool                       ar_hydro_speed_coupling_enabled = true;
    float                      ar_steering_sensitivity = 1.0f;
    float                      ar_hydro_aileron_command = 0.0f;
    float                      ar_hydro_aileron_state = 0.0f;
    float                      ar_hydro_rudder_command = 0.0f;
    float                      ar_hydro_rudder_state = 0.0f;
    float                      ar_hydro_elevator_command = 0.0f;
    float                      ar_hydro_elevator_state = 0.0f;

    // Commands, SlideNodes & Rotators
    CmdKeyArray                ar_command_key;
    std::vector<CommandPairInfo> ar_command_pairs;
    std::vector<SlideNodeDef>  ar_slidenodes;
    bool                       m_has_command_beams = false;
    std::vector<rotator_t>     ar_rotators_storage;
    rotator_t*                 ar_rotators = nullptr;
    int                        ar_num_rotators = 0;
    bool                       ar_engine_hydraulics_ready = true;
    float                      m_prev_fwd_vel = 0.0f;
    float                      m_smooth_fwd_accel = 0.0f;

    // Cameras
    NodeNum_t                  ar_camera_node_pos[MAX_CAMERAS] = {};
    NodeNum_t                  ar_camera_node_dir[MAX_CAMERAS] = {};
    NodeNum_t                  ar_camera_node_roll[MAX_CAMERAS] = {};
    int                        ar_num_cameras = 0;
    NodeNum_t                  ar_main_camera_node_pos = 0;
    NodeNum_t                  ar_main_camera_node_dir = 0;
    NodeNum_t                  ar_main_camera_node_roll = 0;
    float                      ar_camera_up_sign = 1.f;
    Ogre::Quaternion           ar_main_camera_dir_corr = Ogre::Quaternion::IDENTITY;
    std::vector<NodeNum_t>     ar_cinecam_nodes;
    std::vector<NodeNum_t>     ar_camera_rail;
    std::vector<NodeNum_t>     ar_chassis_center_nodes;
    std::vector<NodeNum_t>     ar_orbit_nodes;
    int                        ar_driver_camera = 0;
    Ogre::Vector3 GetOrbitCenter() const;

    // Cabs & Submeshes (deformable body geometry + intra-actor collisions)
    std::vector<SubmeshCabTri> ar_submesh_tris;
    int                        ar_cabs[MAX_CABS * 3] = {};
    int                        ar_num_cabs = 0;
    int                        ar_collcabs[MAX_CABS] = {};
    int                        ar_num_collcabs = 0;
    float                      ar_cab_rest_max_edge[MAX_CABS] = {};
    bool IsCabTriangleStretched(int cabIdx) const
    {
        if (!ar_nodes || cabIdx < 0 || cabIdx >= ar_num_cabs) return false;
        const int i0 = ar_cabs[cabIdx * 3 + 0];
        const int i1 = ar_cabs[cabIdx * 3 + 1];
        const int i2 = ar_cabs[cabIdx * 3 + 2];
        if (i0 < 0 || i1 < 0 || i2 < 0 || i0 >= ar_num_nodes || i1 >= ar_num_nodes || i2 >= ar_num_nodes)
            return true;
        const Ogre::Vector3& a = ar_nodes[i0].AbsPosition;
        const Ogre::Vector3& b = ar_nodes[i1].AbsPosition;
        const Ogre::Vector3& c = ar_nodes[i2].AbsPosition;
        const float rest = (ar_cab_rest_max_edge[cabIdx] > 1e-4f) ? ar_cab_rest_max_edge[cabIdx] : 0.65f;
        const float lim = std::max(rest * 2.15f, rest + 0.35f);
        const float limSq = lim * lim;
        return a.squaredDistance(b) > limSq || b.squaredDistance(c) > limSq || c.squaredDistance(a) > limSq;
    }
    collcab_rate_t             ar_intra_collcabrate[MAX_CABS] = {};
    collcab_rate_t             ar_inter_collcabrate[MAX_CABS] = {};   // legacy, kept zero; see InterCollcabRatesFor
    // Adaptive inter-actor triangle skipping (upstream collcabrate) kept per DIRECTED pair:
    // (owner of the triangles = this actor, the actor whose nodes are tested). One shared array
    // let a miss against one neighbour make the next neighbour skip the same triangle.
    struct InterPairRates
    {
        std::vector<collcab_rate_t> rates;
        uint32_t otherGen = 0;
        uint64_t lastUse = 0;
    };
    std::unordered_map<uint64_t, InterPairRates> m_inter_pair_rates;
    uint64_t m_collision_serial = NextCollisionSerial();   // unique per loaded actor (ids are reindexed)
    uint32_t m_collision_gen = 1;                           // bumped when the actor jumps (teleport, reset, reload)
    uint64_t m_inter_rate_tick = 0;
    uint32_t m_inter_rate_dbg_skips = 0;                    // diagnostics: skipped triangle checks this actor owns
    static uint64_t NextCollisionSerial()
    {
        static std::atomic<uint64_t> s{1};
        return s.fetch_add(1, std::memory_order_relaxed);
    }
    /// Forget every pair cache of this actor (its own triangles AND, via the generation, the caches
    /// other actors keep about it). Call after any discontinuous move.
    void InvalidateInterCollisionRates()
    {
        ++m_collision_gen;
        m_inter_pair_rates.clear();
    }
    /// Rates for this actor's collcabs tested against `other`'s nodes (`linked` = coupled pair mode).
    collcab_rate_t* InterCollcabRatesFor(const Actor& other, bool linked)
    {
        if (ar_num_collcabs <= 0)
            return nullptr;
        ++m_inter_rate_tick;
        if ((m_inter_rate_tick & 1023u) == 0 && m_inter_pair_rates.size() > 8)
        {
            for (auto it = m_inter_pair_rates.begin(); it != m_inter_pair_rates.end();)
                it = (m_inter_rate_tick - it->second.lastUse > 8192) ? m_inter_pair_rates.erase(it) : std::next(it);
        }
        auto& e = m_inter_pair_rates[other.m_collision_serial * 2u + (linked ? 1u : 0u)];
        if (e.otherGen != other.m_collision_gen || e.rates.size() != static_cast<size_t>(ar_num_collcabs))
        {
            e.rates.assign(static_cast<size_t>(ar_num_collcabs), collcab_rate_t{});
            e.otherGen = other.m_collision_gen;
        }
        e.lastUse = m_inter_rate_tick;
        return e.rates.data();
    }
    int                        ar_num_contacters = 0;
    int                        ar_num_contactable_nodes = 0;
    float                      ar_collision_range = DEFAULT_COLLISION_RANGE;
    ground_model_t             ar_submesh_ground_model;
    std::string                ar_submesh_ground_model_name;
    std::vector<std::vector<int>> ar_node_to_node_connections;
    std::vector<std::vector<int>> ar_node_to_beam_connections;

    Ogre::AxisAlignedBox       ar_bounding_box;
    std::vector<std::vector<NodeNum_t>> ar_collision_box_nodes;      // collisionboxes: nodes per box
    std::vector<Ogre::AxisAlignedBox>   ar_collision_bounding_boxes; // collisionboxes: current padded AABBs
    // Truck-file compatibility report produced by LoadFromTruckText (truth of what was consumed)
    TruckCompatReport          ar_compat;
    std::string                ar_section_config;               // active section config ("" = none)
    bool                       ar_simplified_physics = false;
    bool                       ar_disable_aerodyn_turbulent_drag = false;
    bool                       m_has_fusedrag = false;
    node_t*                    m_fusealge_front = nullptr;
    node_t*                    m_fusealge_back = nullptr;
    float                      m_fusealge_width = 0.0f;
    Ogre::Vector3              ar_fusedrag = Ogre::Vector3::ZERO;

    // FlexBodies, Props, ManagedMaterials & MeshWheel visuals
    std::vector<ManagedMaterialDef> ar_managed_materials;
    std::vector<FlexBodyDef>        ar_flexbody_defs;
    float                           ar_smooth_body = -1.0f;    // `;rixof_smooth_body`: strength of the buckling, < 0 = off
    std::vector<PropDef>            ar_prop_defs;
    std::vector<std::vector<PropAnimDef>> ar_prop_anims;
    std::vector<FlareDef>           ar_flares;
    std::vector<FlareRuntime>       ar_flare_rt;
    DashboardData                   ar_dashboard;
    bool                            ar_dash_locked = false;    // set by RoRWorld: a hook of this actor is locked
    int                             ar_dash_ties_mode = 0;     // set by RoRWorld: 0 = not tied, 1 = tying, 2 = tied
    double                          m_odometer_total = 0.0;    // metres
    double                          m_odometer_user = 0.0;
    std::vector<std::pair<int, std::string>> ar_flare_materials;
    std::vector<CouplerDef>         ar_couplers;
    std::vector<ExhaustDef>         ar_exhausts;
    // 'particles' section (upstream ActorSpawner::ProcessParticle): an Ogre particle system template attached
    // to emitterNode, emitting along (emitter - reference). Off until the player toggles them (upstream).
    struct CustomParticleDef { NodeNum_t emitterNode = NODENUM_INVALID; NodeNum_t referenceNode = NODENUM_INVALID; std::string systemName; };
    std::vector<CustomParticleDef>  ar_custom_particles;
    bool                            ar_cparticles_active = false;
    NodeNum_t                       ar_exhaust_pos_node = NODENUM_INVALID;
    NodeNum_t                       ar_exhaust_dir_node = NODENUM_INVALID;
    std::vector<TieDef>             ar_ties;
    std::vector<RopeDef>            ar_ropes;
    std::vector<HookDef>            ar_hooks;
    std::vector<RopableDef>         ar_ropables;
    bool                            ar_has_rope_beams = false;
    std::vector<LockGroupEntry>     ar_lockgroups;
    std::vector<TriggerDef>         ar_triggers;
    std::vector<AnimatorDef>        ar_animators;
    std::vector<SoundSourceDef>     ar_soundsources;
    std::vector<SparkEvent>         ar_spark_events;
    std::vector<VideoCameraDef>     ar_videocameras;
    bool                            ar_forward_commands = false;
    bool                            ar_import_commands = false;
    bool                            ar_lockgroup_default_nolock = false;
    float                           ar_tyre_pressure = 50.0f;
    // Non-upstream tread pressure limit on tyre contact force. Off by default
    // so RoR mods handle as upstream; kept across SoftReset.
    bool                            ar_tyre_load_sensitivity = false;
    uint32_t                        m_mud_tick = 0;
    bool                            ar_ror_tyres = true;  // tyre friction of upstream Rigs of Rods
    float                           ar_speedo_max_kph = 140.0f;
    std::vector<float>              ar_wheel_pressure;
    std::vector<bool>               ar_wheel_punctured;
    std::vector<bool>               ar_wheel_shredded;       // true = rubber blown/shredded off, rolling on bare metal rim!
    std::vector<float>              ar_wheel_deflation;      // 0.0 = inflated, 1.0 = completely flat on rim
    std::vector<float>              ar_wheel_heat_timer;
    std::vector<float>              ar_wheel_flat_run_timer; // Driving fast on a flat tyre shreds the rubber off the rim
    std::vector<float>              ar_wheel_base_friction;
    int                             ar_puncture_event_count = 0;
    int                             ar_last_punctured_wheel = -1;
    bool                            ar_cc_enabled = false;
    float                           ar_cc_target_speed_ms = 0.0f;
    float                           ar_cc_integral = 0.0f;
    // .truck 'cruisecontrol <min speed m/s> <autobrake 0/1>': lower bound of the set speed, and whether the
    // cruise control may brake to hold it downhill (upstream cc_target_speed_lower_limit / cc_can_brake).
    bool                            ar_cc_has_directive = false;
    float                           ar_cc_min_speed_ms = 0.0f;
    bool                            ar_cc_can_brake = false;
    float                           m_cc_brake = 0.0f;       // autobrake share of ar_brake (0 unless cruising)
    // .truck 'speedlimiter <max speed m/s>' (upstream sl_enabled / sl_speed_limit).
    bool                            ar_sl_enabled = false;
    float                           ar_sl_speed_limit_ms = 0.0f;
    float                           m_user_throttle = 0.0f;
    float                           m_user_brake = 0.0f;     // brake as last set by the player (ar_brake may add autobrake)
    // Source of the last LoadFromTruckText (re-used by the mechanism probe)
    std::shared_ptr<const std::string> m_src_text;
    std::string                     m_src_filename;
    std::string                     m_src_section_config;
    std::string                     m_src_torque_models;
    std::string                     m_src_inertia_models;
    mutable std::shared_ptr<MechanismProbeResult> m_mech_probe;
    bool                            ar_headlights_on = false;
    int                             ar_headlight_mode = 0; // 0=OFF, 1=LOW BEAM (or ON), 2=HIGH BEAM
    int                             ar_explicit_headlight_modes = 0; // 0=auto, 1=single ON/OFF, 2=low+high (;rixof_headlight_modes)
    mutable int                     ar_headlight_modes_cached = -1;
    int                             ar_explicit_tow_front = -1; // optional ;rixof_tow_points <front> <rear>
    int                             ar_explicit_tow_rear = -1;
    bool                            ar_radio_load_on = false;   // active in-car radio audio draw on battery
    bool                            ar_fog_lights_on = false;
    bool                            ar_beacons_on = false;
    mutable bool                    ar_light_caps_cached = false;
    mutable bool                    ar_has_fog_lights_cached = false;
    mutable bool                    ar_has_beacons_cached = false;
    mutable bool                    ar_has_main_f_cached = false;
    float                           ar_beacon_timer = 0.0f;
    int                             ar_blinker_mode = 0; // 0=OFF, 1=LEFT, 2=RIGHT, 3=HAZARDS
    float                           ar_blinker_timer = 0.0f;
    float                           ar_blinker_half_period = 0.38f; // s; from the l/r flares' blink delay when set
    bool                            ar_blinker_phase = false;
    bool                            ar_trailer_has_power = false;
    bool                            ar_trailer_reverse_light = false;
    std::vector<FlexBodyInstance>   ar_flexbodies;
    std::vector<FlexWheelVisual>    ar_wheel_visuals;
    AirbagSensor                    ar_airbag_sensor;
    AirbagDeployment                ar_airbags;
    OccupantSection                 ar_occupants; // seats and controls from the `occupants` section
    // The driver's hand moves the gear lever: shifterman1, shifterman2, gear number, shifterseq. Used while fresh.
    float                           ar_gear_lever[4] = {-1.f, 0.5f, 0.f, 0.f};
    int                             ar_gear_lever_fresh = 0; // visual updates left
    mutable int                     ar_gear_lever_prop = -1; // the prop drawn as the lever, found by get_occupants_for
    // Tailpipe ends set by the fitted parts, in `nodes` coordinates. Empty = the `exhausts` section.
    struct ExhaustPoint { int node = 0; Ogre::Vector3 offset; };
    std::vector<ExhaustPoint>       ar_exhaust_points;
    std::vector<std::pair<std::string, int>> ar_part_zones; // mesh name in lower case (or prefix*) -> part
    std::unordered_map<std::string, RawMeshData> ar_loaded_meshes;
    std::unordered_map<std::string, std::vector<RawMeshData>> ar_loaded_submeshes;

    int                        ar_underwater_nodes = 0;
    bool                       ar_in_water = false;
    int                        ar_lava_nodes = 0;
    bool                       ar_in_lava = false;
    float                      ar_lava_exposure = 0.0f;
    bool                       m_lava_warned = false;
    void                       UpdateLavaHazard(float dtUpdate);

    // Ground-vehicle crash engine, radiator & fuel-tank damage + fluid reservoirs (0.0..1.0)
    float                      ar_engine_damage = 0.0f;
    float                      ar_radiator_damage = 0.0f;
    float                      ar_fuel_tank_damage = 0.0f;
    float                      ar_oil_level = 1.0f;
    float                      ar_coolant_level = 1.0f;
    float                      ar_fuel_level = 1.0f;

    struct EngineThermalConfig
    {
        float ambient_temp_c = 22.0f;
        float normal_temp_c = 82.0f;
        float thermostat_open_c = 76.0f;
        float thermostat_full_c = 92.0f;
        float steam_temp_c = 96.0f;
        float boil_temp_c = 108.0f;
        float overheat_power_start_c = 112.0f;
        float overheat_wear_start_c = 118.0f;
        float max_temp_c = 155.0f;

        float heat_idle_c_per_s = 1.25f;
        float heat_load_c_per_s = 4.90f;
        float heat_rpm2_c_per_s = 2.15f;
        float heat_low_oil_mult = 1.40f;
        float heat_eng_dmg_mult = 0.65f;
        float heat_fire_c_per_s = 11.50f;
        float residual_heat_charge_rate = 0.14f;
        float residual_heat_release_rate = 0.11f;
        float residual_heat_max_c_per_s = 1.65f;

        float rad_cool_coeff = 0.070f;
        float rad_cool_engine_off_factor = 0.24f;
        float passive_cool_running = 0.008f;
        float passive_cool_off = 0.014f;
        float airflow_base = 0.60f;
        float airflow_speed_gain = 0.72f;
        float airflow_ref_speed_ms = 24.0f;

        float rad_beam_strain_thresh = 0.055f;
        float rad_beam_strain_scale = 3.60f;
        float rad_damage_leak_thresh = 0.16f;
        float coolant_pump_idle_pressure = 0.32f;
        float coolant_pump_rpm_pressure = 0.78f;
        float coolant_thermal_pressure_gain = 0.48f;
        float coolant_pressure_rise_rate = 1.80f;
        float coolant_pressure_decay_rate = 0.22f;
        float coolant_leak_min_rate = 0.0045f;
        float coolant_leak_max_rate = 0.058f;
        float coolant_boil_rate = 0.026f;

        float oil_damage_leak_thresh = 0.14f;
        float oil_leak_min_rate = 0.015f;
        float oil_leak_max_rate = 0.052f;
        float fuel_damage_leak_thresh = 0.22f;
        float fuel_leak_min_rate = 0.016f;
        float fuel_leak_max_rate = 0.050f;

        float overheat_power_drop_max = 0.42f;
        float thermal_wear_power_drop_max = 0.62f;
        float thermal_wear_base_rate = 0.028f;
        float thermal_wear_temp_gain = 0.115f;
        float thermal_wear_rpm_gain = 0.75f;
        float oil_seize_idle_rate = 0.055f;
        float oil_seize_rpm2_rate = 0.34f;

        float fire_hot_surface_c = 130.0f;
        float fire_oil_leak_dmg_thresh = 0.26f;
        float fire_fuel_leak_dmg_thresh = 0.22f;
        float fire_risk_temp_rate = 0.18f;
        float fire_risk_impact_thresh = 0.50f;
        float fire_risk_decay_rate = 0.18f;
        float fire_engine_only_burnout_sec = 15.0f;
        float explosion_tank_dmg_thresh = 0.20f;
        float explosion_heat_rate_tank_zone = 0.24f;
        float explosion_heat_rate_spread = 0.15f;
        float explosion_min_fuel = 0.04f;
    };
    static EngineThermalConfig s_thermal_cfg;
    static void LoadThermalConfig(const std::string& cfgText);

    // BeamNG-style engine thermodynamics, cooling pressure, residual heat soak, oil pressure, seizure & realistic fire
    float                      ar_engine_temp_c = 82.0f;
    float                      ar_ambient_temp_c = 22.0f;    // live outdoor air temperature synced from RoRWorld::Weather
    float                      ar_weather_rain = 0.0f;       // 0..1 synced from RoRWorld::Weather
    float                      ar_weather_wet = 0.0f;        // 0..1 wet road moisture
    float                      ar_weather_snow = 0.0f;       // 0..1 snowfall intensity
    bool                       ar_winter_mode = false;       // synced from RoRWorld::IsWinterMode()
    void                       CoolEngineToAmbient();
    bool                       ShutOffAirIntake();
    void                       ResetBrakeThermals();
    void                       UpdateBrakeThermals(Collisions* collisions, float dtUpdate, bool hasWater, float waterLine);
    float                      GetBrakeFadeFactor(int wheelIdx) const;
    float                      GetWheelBrakeDiscFactor(int wheelIdx) const;
    float                      GetMaxBrakeTempC() const;
    float                      GetMaxBrakeSteam() const;
    float                      GetMaxDiscWarp() const;
    bool                       HasCrackedDisc() const;
    void                       ResetTyreThermals(bool exactAmbient = false);
    void                       UpdateTyreThermals(Collisions* collisions, float dtUpdate, bool hasWater, float waterLine);
    bool                       IsSportDriftTyre() const;
    bool                       IsHeavyOffroadTyre() const;
    float                      GetTyreTempGripFactor(int wheelIdx) const;
    float                      GetMaxTyreTempC() const;

    // Dual-circuit hydraulic brake system (Circuit 0: FL+RR / front; Circuit 1: FR+RL / rear)
    // Losing one circuit drops that diagonal to 0% (~50% total stopping power + pull); losing both = 0% pedal brake!
    float                      ar_brake_circuit_damage[2] = {0.0f, 0.0f};
    float                      ar_brake_circuit_fluid[2] = {1.0f, 1.0f};
    float                      ar_brake_circuit_pressure[2] = {1.0f, 1.0f};
    int                        ar_brake_circuit_leak_wheel[2] = {-1, -1};
    bool                       ar_brake_circuit_empty_notified[2] = {false, false};
    bool                       ar_handbrake_cable_snapped = false;
    bool                       ar_disc_warp_notified = false;
    bool                       ar_disc_crack_notified = false;
    // Aggregate mirrors kept in sync for backward-compatible HUD/telemetry
    float                      ar_brake_line_damage = 0.0f;    // max(circuit A, circuit B)
    float                      ar_brake_fluid_level = 1.0f;    // avg(circuit A, circuit B)
    float                      ar_brake_line_pressure = 1.0f;  // avg(circuit A, circuit B), drops to 0.0 when both empty!
    int                        ar_brake_leak_wheel = -1;       // leaking wheel index (-1 = underhood master cylinder)
    uint8_t                    ar_brake_fail_event = 0;        // 1=leak, 2=total loss (0%), 3=1 circuit lost, 4=disc warped, 5=disc cracked
    bool                       ar_brake_leak_notified = false;
    bool                       ar_brake_empty_notified = false;
    void                       AssignBrakeCircuits();
    void                       ResetBrakeHydraulics();
    void                       UpdateBrakeHydraulics(float dtUpdate);
    float                      GetBrakeHydraulicFactor(int wheelIdx = -1) const;
    Ogre::Vector3              GetBrakeLeakPosition(int circuit = -1) const;

    // 12V Battery & Alternator system (cold-crank drain, lights-on drain, water short, front crash disconnect, alternator recharge)
    // + EV traction battery thermal model (unlocked S+ sustained high-speed Joule heating, BMS derating & thermal cutoff)
    float                      ar_battery_charge = 1.0f;       // 0..1 state of charge
    float                      ar_battery_health = 1.0f;       // 0..1 cell/terminal health (degraded by water short / front smash / extreme overheat)
    float                      ar_battery_temp_c = 22.0f;      // EV pack / battery temperature (C)
    bool                       ar_battery_dead = false;        // true = cannot crank starter or power lights with engine off
    bool                       ar_battery_thermal_cutoff = false; // EV BMS thermal cutoff (>=96C until cooled <=70C)
    bool                       ar_battery_jump_bypass = false; // allows jump-start even with crushed front bay
    bool                       ar_battery_low_notified = false;
    bool                       ar_battery_dead_notified = false;
    bool                       ar_battery_overheat_notified = false;
    bool                       ar_battery_cutoff_notified = false;
    uint8_t                    ar_battery_event = 0;           // 1=low, 2=dead, 3=water short, 4=jump-started, 5=EV overheat, 6=EV BMS cutoff, 7=EV cooled
    void                       ResetBattery();
    void                       UpdateBattery(float dtUpdate);
    float                      GetBatteryVoltage() const;
    float                      GetBatteryCrankFactor() const;
    float                      GetBatteryChargeFactor() const; // the same without the frost
    float                      GetLightVoltageScale() const;
    bool                       TriggerFault(const std::string& faultId);

    // Clutch thermal, wear & slip physics (snow/mud/hill load, cold ambient cooling, water quench + wet slip, burn smoke)
    float                      ar_clutch_temp_c = 28.0f;       // deg C (starts at outdoor ambient)
    float                      ar_clutch_wear = 0.0f;          // 0..1 permanent glazing/burn wear until reset
    float                      ar_clutch_wet = 0.0f;           // 0..1 bellhousing water ingress (brief wet slip)
    float                      ar_clutch_smoke = 0.0f;         // 0..1 burn smoke / water steam intensity
    uint8_t                    ar_clutch_event = 0;            // 1 = overheating/slipping, 2 = burned
    bool                       ar_clutch_hot_notified = false;
    bool                       ar_clutch_burn_notified = false;
    void                       ResetClutchThermals(bool exactAmbient = false);
    void                       UpdateClutchThermals(Collisions* collisions, float dtUpdate, bool hasWater, float waterLine);
    float                      GetClutchGripFactor() const;
    Ogre::Vector3              GetClutchPosition() const;
    float                      ar_residual_heat = 0.0f;      // 0..1 stored block heat released after engine off
    float                      ar_coolant_pressure = 0.0f;   // 0..1.5 water pump + thermal pressure (decays smoothly on stop)
    float                      ar_coolant_leak_flow = 0.0f;  // 0..1 actual physical outflow driving level drain & visual jet
    float                      ar_thermal_wear = 0.0f;       // 0..1 irreversible overheat damage (never auto-heals on cool)
    float                      ar_oil_seize_progress = 0.0f;
    bool                       ar_oil_pressure_low = false;
    bool                       ar_engine_seized = false;
    bool                       ar_seize_sound_pending = false;
    float                      ar_oil_burn_wear = 0.0f;       // 0..1 worn piston rings / seals -> blue-grey oil smoke & consumption
    float                      ar_head_gasket_dmg = 0.0f;     // 0..1 blown head gasket -> dense white exhaust steam & overheat
    float                      ar_cold_oil_viscosity = 0.0f;  // 0..1 thick sub-zero oil drag until block warms up
    bool                       ar_diesel_runaway = false;     // runaway on crankcase oil (key won't stop, huge smoke + exhaust flames!)
    float                      ar_runaway_intensity = 0.0f;   // 0..1 escalates over ~2.5s
    float                      ar_rollover_oil_timer = 0.0f;  // seconds upside-down/on-side with running diesel (breather oil flood!)
    uint8_t                    ar_oil_event = 0;              // 1=oil burn/cold-rev wear, 2=head gasket, 3=runaway start, 4=runaway snuffed

    // Engine flooding: water reaching the air intake stalls a running engine (hydrolock and a dead
    // engine at high revs); a wet engine cranks without firing until the water is pumped out.
    float                      ar_intake_water = 0.0f;    // 0..1 water in the intake / cylinders
    float                      ar_intake_depth = -9.0f;   // m: water level minus intake height (> 0 = intake under water)
    bool                       ar_engine_flooded = false; // ignition blocked by water
    bool                       ar_hydrolocked = false;    // destroyed by hydrolock (until repair)
    bool                       ar_has_snorkel = false;
    uint8_t                    ar_flood_event = 0;        // pending HUD event: 1 = stalled by water, 2 = hydrolock, 3 = fire put out
    NodeNum_t                  m_intake_node = -1;
    bool                       m_water_present = false;
    float                      m_water_line = 0.0f;
    void                       ResetFloodState();
    void                       UpdateEngineFlooding(float dtUpdate, bool engRunning, float rpmFrac, float throttle);
    float                      GetWaterDepthAt(const Ogre::Vector3& p) const { return m_water_present ? (m_water_line - p.y) : -9.0f; }

    bool                       ar_fire_enabled = true;
    float                      ar_fire_intensity = 0.0f;  // 0..1 active flame strength
    float                      ar_fire_risk = 0.0f;       // 0..1 ignition accumulator (needs combustible leak + heat/impact)
    float                      ar_fuel_tank_heat = 0.0f;  // 0..1+ tank heating before optional detonation
    float                      ar_fire_timer = 0.0f;      // seconds burning
    float                      ar_fire_burn_rem = 0.0f;   // post-explosion or burnout smolder countdown
    uint8_t                    ar_fire_zone = 0;          // 0=none, 1=engine, 2=fuel_tank, 3=both
    bool                       ar_exploded = false;
    bool                       ar_disassembled = false;
    float                      m_recent_impact_heat = 0.0f;
    int                        m_prev_broken_for_fire = 0;
    int                        m_prev_deformed_for_fire = 0;

    struct ExplosionEvent
    {
        Ogre::Vector3 pos{0.0f, 0.0f, 0.0f};
        float radius = 5.0f;
    };
    std::vector<ExplosionEvent> ar_explosion_events;

    std::vector<int>           m_radiator_beams;
    std::vector<int>           m_engine_beams;
    std::vector<int>           m_fuel_tank_beams;
    std::vector<NodeNum_t>     m_radiator_nodes;
    std::vector<NodeNum_t>     m_engine_bay_nodes;
    std::vector<NodeNum_t>     m_oil_sump_nodes;
    std::vector<NodeNum_t>     m_fuel_tank_nodes;
    Ogre::Vector3              GetEngineBayPosition() const;
    Ogre::Vector3              GetOilSumpPosition() const;
    Ogre::Vector3              GetFuelTankPosition() const;
    void                       GetRadiatorLeakSource(Ogre::Vector3& outPos, Ogre::Vector3& outDir) const;
    void                       InitEngineBayDamageZones();
    void                       UpdateEngineAndRadiatorDamage(float dtUpdate = 1.0f / 60.0f);
    void                       UpdateSurfaceScratches(float dtUpdate = 1.0f / 60.0f);
    void                       RecordLocalScrape(NodeNum_t nodeIdx, const Ogre::Vector3& worldPos, const Ogre::Vector3& worldVel, float intensity, float radius = 0.20f);
    std::vector<ScrapeStamp>   m_pending_scrapes;
    void                       UpdateTyrePressureAndPunctures(float dtUpdate = 1.0f / 60.0f);
    bool                       PunctureWheel(int wheelIdx = -1);
    bool                       ShredWheel(int wheelIdx = -1);
    bool                       IsWheelShredded(int wheelIdx) const;
    int                        GetShreddedWheelCount() const;
    void                       RepairTyres();
    void                       Refuel(float amountFrac = 1.0f);
    int                        GetPuncturedWheelCount() const;
    struct LandingLegPair
    {
        int pairIdx = -1;
        int retractKey = 0; // key that lifts the support feet off the ground
        int extendKey = 0;
    };
    // Trailer support legs / jacks: command pairs whose description names them (leg/stand/support/...), or - for
    // undescribed commands on non-driveable actors - pairs whose beams end on a low non-tyre ground-contact node.
    std::vector<LandingLegPair> FindLandingLegPairs() const;
    int                        FindLandingLegCommandPair() const;
    bool                       SetLandingLegsExtended(bool extended);
    bool                       AreLandingLegsExtended() const;
    void                       Ignite(uint8_t zone = 2, float initialIntensity = 0.35f);
    void                       TriggerFuelExplosion();

    void SetStaticBroadphase(const Ogre::AxisAlignedBox& safeBox, bool skipStatic, float staticMaxY = 1e30f)
    {
        m_static_safe_box = safeBox;
        m_skip_static_collisions = skipStatic;
        m_static_max_y = staticMaxY;
    }

    int GetLastFlexReskinCount() const { return m_last_flex_reskin_count; }
    int GetTotalFlexBodyCount() const { return static_cast<int>(ar_flexbodies.size()); }

private:
    friend struct WorldSnapshotStream;
    void CalcNodes(Collisions* collisions, float gravity, bool hasWater, float waterLine, float waterTime);
    void CalcFuseDrag();
    void CalcDifferentials();
    void ApplyTransferDrive();
    void CalcWheels(bool doUpdate, int num_steps);
    void CalcSnowResistance(Collisions* collisions);
    void CalcMudWheels(Collisions* collisions);
    void ShareUnderside();
    void CalcShocks(bool doUpdate, int num_steps);
    void UpdateSteering();
    void UpdateCruiseControl(bool doUpdate);
    void ApplySpeedLimiter();
    void CalcHydros();
    void CalcCommands(bool doUpdate);
    void CalcSlideNodes();
    void CalcTruckEngine(bool doUpdate);
    float m_step_dt = PHYSICS_DT;
    bool  m_step_limits_dirty = true; // recompute per-node beam stability limits on next SetPhysicsStep()
    bool  m_wheel_connectivity_dirty = false; // BFS check wheel<->chassis reachability when a beam breaks
    void  CheckWheelMounts();
    void  BreakDetacherGroup(int group, bool mountSheared = false);
    void  UpdateWheelConnectivity();
    void  CutVirtualBeamsForWheel(int wheelIdx);
    bool ar_rigid_chassis = false;
    bool m_rigid_active = false;
    bool m_rigid_partition_built = false;
    bool m_rigid_dirty = true;
    std::vector<uint8_t> m_node_is_rigid;
    std::vector<int> m_rigid_nodes;
    std::vector<int> m_free_nodes;
    std::vector<Ogre::Vector3> m_rigid_local_offsets;
    std::vector<int> m_rigid_active_beams;
    Ogre::Vector3 m_rigid_cm = Ogre::Vector3::ZERO;
    Ogre::Vector3 m_rigid_vel = Ogre::Vector3::ZERO;
    Ogre::Quaternion m_rigid_rot = Ogre::Quaternion::IDENTITY;
    Ogre::Vector3 m_rigid_angvel = Ogre::Vector3::ZERO;
    float m_rigid_mass = 0.0f;
    float m_rigid_inv_mass = 0.0f;
    Ogre::Matrix3 m_rigid_inertia{};
    Ogre::Matrix3 m_rigid_inv_inertia{};

    void BuildRigidChassisPartition();
    void CaptureRigidChassisState();

    // -------------------------------------------------------------------------
    // LITE 120 Hz Rigid-Body + Raycast Wheel + Drift + Zero-Bounce + Min-Damage
    // -------------------------------------------------------------------------
    struct PanelPartState
    {
        enum Kind : uint8_t
        {
            PART_BODY = 0,
            PART_HOOD = 1,
            PART_FRONT_BUMPER = 2,
            PART_REAR_BUMPER = 3,
            PART_TRUNK = 4,
            PART_DOOR_LEFT = 5,
            PART_DOOR_RIGHT = 6
        };
        Kind kind = PART_BODY;
        Ogre::Vector3 hingeLocal = Ogre::Vector3::ZERO; // in chassis (fwd, up, right)
        Ogre::Vector3 handleLocal = Ogre::Vector3::ZERO; // latch/handle point in chassis local
        Ogre::Vector3 centerLocal = Ogre::Vector3::ZERO;
        float openAngle = 0.0f;
        float openAngVel = 0.0f;
        bool detached = false;
        float halfHeight = 0.14f;
        float halfRadius = 0.36f;
    };

    std::vector<PanelPartState> m_parts;
    bool m_parts_built = false;
    Handling m_handling;
    BikeState m_bike;
    void SetupBike(float maxLeanDeg, int headLow, int headHigh);
    void UpdateBike();
    void BikeRider(float lean, float leanRate, float speed, float yawRate, float slide, bool grounded, float& leanAccel);
    float m_tune_power_mul = 1.0f;
    float m_tune_grip_mul = 1.0f;
    float m_tune_susp_mul = 1.0f;
    float m_tune_ride_height = 0.0f;
    bool m_tune_bases_captured = false;
    std::vector<std::pair<int, float>> m_tune_base_tyre_fric;
    struct
    {
        SuspensionTuning tuning;
        std::vector<SuspensionSpring> springs;
        std::vector<SuspensionCorner> corners;
        bool analyzed = false, touched = false, extras = false, oneAxle = false;
        float shockShare = 0.f;
        float height[2] = {0.f, 0.f}; //!< on the way to tuning.height
        float airHeight[4] = {0.f, 0.f, 0.f, 0.f}; //!< live pneumatic bag offset (FL, FR, RL, RR)
        float airTankPsi = 145.f;
        float airVentRate = 0.f;
        bool  airCompressorOn = false;
        int iterations = 0;
    } m_susp;
    void ApplySuspension();
    void ApplySuspensionLengths();
    void CalcSuspensionExtras();
    uint8_t m_panel_open_mask = 0; // bit0=Hood, bit1=Trunk, bit2=LeftDoor, bit3=RightDoor
    uint64_t m_hidden_flex_mask = 0;
    Ogre::Vector3 m_prev_panel_vel = Ogre::Vector3::ZERO;

    void BuildPanelTable();
    void StepPanelHingesAndApply(float dtVis);

    struct NetSnapshot
    {
        double   recv_ms = 0.0;
        uint32_t sender_ms = 0;
        bool     is_proxy = false;
        Ogre::Vector3 center_pos = Ogre::Vector3::ZERO;
        Ogre::Vector3 forward_dir = Ogre::Vector3::UNIT_X;
        Ogre::Vector3 up_dir = Ogre::Vector3::UNIT_Y;
        float    rpm = 0.0f;
        float    throttle = 0.0f;
        float    brake = 0.0f;
        float    steer = 0.0f;
        float    wheel_speed = 0.0f;
        int16_t  gear = 0;
        uint16_t flags = 0;
        std::vector<Ogre::Vector3> node_pos;
        std::vector<float> wheel_rp;
        std::vector<uint8_t> damaged_bits;
        std::vector<uint8_t> cmd_progress;
        bool     has_damage_state = false;
        bool     has_ext_damage_state = false;
        uint8_t  eng_dmg = 0;
        uint8_t  rad_dmg = 0;
        uint8_t  fuel_dmg = 0;
        uint8_t  oil_lvl = 255;
        uint8_t  coolant_lvl = 255;
        uint8_t  fuel_lvl = 255;
        uint8_t  temp_u8 = 82;
        uint8_t  fire_u8 = 0; // bits 0..4 = fire_intensity(0..31), bits 5..6 = fire_zone(0..3), bit 7 = exploded
        uint8_t  coolant_flow_u8 = 0; // 0..255 -> ar_coolant_leak_flow (0..1)
        uint8_t  state_flags_u8 = 0;  // bit0 = seized, bit1 = oil_low, bits2..7 = thermal_wear(0..63)
        std::vector<uint8_t> brake_temps; // optional "BK" trailer: per-wheel brake temp encoded as (tempC - 20)/4
    };
    struct WheelTyreBeamRef
    {
        int beamIdx = -1;
        int wheelIdx = -1;
        float baseK = 0.0f;
        float baseD = 0.0f;
        float baseL = 0.0f;
        float rimTargetL = 0.0f; // Exact geometric length when outer tyre nodes collapse onto wh_rim_radius!
        bool isRadial = false;   // Connects tyre tread node to axis/rim node (controls tyre height!)
    };
    std::vector<std::pair<int, float>> m_wheel_beam_base_k;
    std::vector<WheelTyreBeamRef> m_wheel_tyre_beams;
    std::vector<float> m_net_cmd_progress;
    void CalcTriggersAndAnimators();
    void CalcAnimators(const hydrobeam_t& hydrobeam, float& cstate, int& div); // upstream Actor::CalcAnimators
    float m_anim_previous_crank = 0.f;
    float m_anim_shift_timer = 0.f;
    int   m_anim_previous_gear = 0;
    void BuildNetworkNodeTable();
    void ApplyNetworkWheelsAndState(const NetSnapshot& s1, const NetSnapshot& s2, float t, double dtSec);
    mutable std::vector<int> m_net_non_tyre_nodes;
    std::vector<NetSnapshot> m_net_snapshots;
    std::vector<Ogre::Vector3> m_net_last_local_nodes;
    std::vector<uint8_t> m_net_last_damaged_bits;
    double m_net_time_offset_ms = 0.0;
    double m_net_jitter_ms = 12.0;
    double m_net_last_recv_ms = 0.0;
    uint32_t m_net_last_sender_ms = 0;
    bool   m_net_clock_synced = false;
    bool   m_net_proxy_mode = false;
    bool   m_net_peer_paused = false;
    double m_net_last_interp_ms = 0.0;
    float  m_net_proxy_wheel_angle = 0.0f;
    Ogre::Vector3 m_net_rest_center = Ogre::Vector3::ZERO;
    Ogre::Matrix3 m_net_rest_inv_basis{};
    bool   m_net_rest_basis_ready = false;

    std::vector<Ogre::Vector2> m_beam_step_scale;
    std::vector<float> m_beam_step_cap;
    Ogre::AxisAlignedBox m_static_safe_box;
    unsigned int m_wall_step = 0;
    bool m_skip_static_collisions = false;
    float m_static_max_y = 1e30f;
    int m_last_flex_reskin_count = 0;
    template<bool coarse, bool rigidMode> void CalcBeams(bool trigger_hooks);
    float m_crush_time = 0.0f;               // s left of taking an impact and of the recovery after it (see CalcBeams)
    std::vector<float> m_crush_strain;       // m, how much of its strain each beam holds without a force meanwhile
    void CalcShocks2(int i, Ogre::Real difftoBeamL, Ogre::Real& k, Ogre::Real& d, Ogre::Real v);
    void CalcShocks3(int i, Ogre::Real difftoBeamL, Ogre::Real& k, Ogre::Real& d, Ogre::Real v);
    void CalcCabCollisions();
    /// Body panels and beams against thin upright posts: the nodes alone would let a post slip in between them.
    void CalcPostCollisions(Collisions* collisions, bool doUpdate);
    struct NearPost
    {
        static_post_t post;
        std::vector<int> panels; //!< indices into ar_collcabs
        std::vector<int> beams;
    };
    std::vector<NearPost> m_near_posts;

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
        const std::string& band_material,
        float max_extension = 0.0f);

    void BuildDualRingWheelNodesAndBeams(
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
