/*
    This source file is part of Rigs of Rods Android Port (Rixof)
    Rotation-Invariant Car-Local Seated Hybrid III Dummy Physics +
    120 Hz 12-Node In-Cabin Limp Ragdoll (crash & rollover!) +
    120 Hz World-Space Ejection Ragdoll with 2-Box OBB Vehicle Collision +
    Auto Seat Detector (including single-seat special equipment) & 6-DOF Head-Cam.
*/

#pragma once

#include "OgreMathCompat.h"
#include "RoROccupants.h"

#include <array>
#include <memory>
#include <string>
#include <vector>

namespace RoR {

class Actor;
class Collisions;
class TerrainHeightQuery;

// Height scale the seated pose below was drawn for
constexpr float DUMMY_BODY_SCALE = 0.78f;

struct VehicleSeatInfo
{
    int slot = 0;            // 0=Driver, 1=Passenger, 2=Rear Left, 3=Rear Right
    std::string label;       // "Driver", "Passenger", "Rear Left", "Rear Right"
    Ogre::Vector3 localPos{0.0f, 0.0f, 0.0f}; // pelvis anchor in canonical vehicle frame (x=right, y=up, z=fwd)
    bool isSingleSeatCab = false;
    bool hasSteeringWheel = false;
    Ogre::Vector3 steerLocal{0.0f, 0.0f, 0.0f}; // steering wheel center (x=right, y=up, z=fwd)
    // From the `occupants` section
    bool fromSection = false;
    bool isDriver = false;
    float yawDeg = 0.0f, reclineDeg = 0.0f, scale = DUMMY_BODY_SCALE;
    bool hasFeet = false;
    Ogre::Vector3 feetLocal[2];      // soles, left and right
};

// The steering wheel as its prop shows it. The rim is measured on the mesh, so hands fit any wheel.
struct SteeringWheelInfo
{
    int propSlot = 0;                // index among the props that have a loaded mesh
    std::string meshName;
    Ogre::Vector3 center;            // rim centre, in mesh coordinates
    Ogre::Vector3 axis;              // unit, towards the driver
    Ogre::Vector3 up;                // unit, 12 o'clock while driving straight ahead
    Ogre::Vector3 upRest;            // the same direction in the coordinates of the `nodes` section
    float radius = 0.18f;
    float thickness = 0.0f;       // of the rim, along the axis
    Ogre::Vector3 local;             // rim centre in the canonical vehicle frame (x=right, y=up, z=fwd)
};

// Rigid transform from the coordinates of the `nodes` section to the world.
struct OccupantTransform
{
    Ogre::Vector3 origin, x, y, z;
};

struct CrashDummy
{
    static constexpr int NUM_NODES = 12;
    static constexpr size_t MAX_COUNT = 48; // in the whole world
    enum NodeId : int
    {
        N_PELVIS  = 0,
        N_CHEST   = 1,
        N_NECK    = 2,
        N_HEAD    = 3,
        N_L_ELBOW = 4,
        N_L_HAND  = 5,
        N_R_ELBOW = 6,
        N_R_HAND  = 7,
        N_L_KNEE  = 8,
        N_L_FOOT  = 9,
        N_R_KNEE  = 10,
        N_R_FOOT  = 11
    };

    int id = 0;
    int actorIdx = -1;
    int seatSlot = 0;
    std::string seatLabel = "Driver";

    // Canonical seat anchor (x=right, y=up, z=fwd) + user manual offset (meters)
    Ogre::Vector3 baseSeatLocal{0.0f, 0.0f, 0.0f};
    Ogre::Vector3 manualOffset{0.0f, 0.0f, 0.0f};
    bool hasSteeringWheel = false;
    Ogre::Vector3 steerLocal{0.0f, 0.0f, 0.0f};

    // Body: 1.0 = full human height. A larger body than DUMMY_BODY_SCALE grows around the head (the driver camera
    // stays where it was) or, when the vehicle file gives the hip point, around the hip.
    float bodyScale = DUMMY_BODY_SCALE;
    float reclineDeg = 0.0f;
    float yawDeg = 0.0f;
    bool anchorHip = false;
    bool isDriver = false;
    bool customSeat = false;
    bool hasFeet = false;
    Ogre::Vector3 feetLocal[2];

    // Per-vehicle cabin interior bounds (for realistic in-cabin limp ragdoll containment!)
    Ogre::Vector3 cabMinLocal{-0.70f, -0.45f, -0.80f};
    Ogre::Vector3 cabMaxLocal{ 0.70f,  0.85f,  0.80f};
    bool hasCabinBounds = false;

    // The seat belt (the name is older than the belt):
    //   true  (DEFAULT) = wears a belt: thrown about by a hit and back upright, senseless in the belt after a very heavy one
    //   false           = no belt: slides forward under braking, a hit throws him into the wheel and the dashboard and he
    //                     stays there senseless; a heavy one throws him out through the windscreen
    bool stayInCabin = true;
    bool belted = false;          // has the belt on now: a belted seat, not fallen out of it, see Step
    bool ragdollInCabin = false;
    float throwTimer = 0.0f;      // s, just thrown out of the seat without a belt: the hit may still grow into one that throws out of the car
    bool ejected = false;
    float ejectGraceTimer = 0.0f;
    float ejectExitTimer = 0.0f;  // brief windshield-exit pass for ejected mode
    float peakImpactG = 0.0f;
    // Per-zone biomechanical injury state (0.0 = healthy, 0.25 = bruised, 0.55 = fracture, 0.85+ = critical).
    enum InjuryZone : int
    {
        IZ_HEAD   = 0,
        IZ_NECK   = 1,
        IZ_CHEST  = 2,
        IZ_PELVIS = 3,
        IZ_ARM_L  = 4,
        IZ_ARM_R  = 5,
        IZ_LEG_L  = 6,
        IZ_LEG_R  = 7,
        NUM_INJURY_ZONES = 8
    };
    enum InjuryCauseBits : uint32_t
    {
        CAUSE_WHEEL   = 1u << 0,
        CAUSE_AIRBAG  = 1u << 1,
        CAUSE_BELT    = 1u << 2,
        CAUSE_CABIN   = 1u << 3,
        CAUSE_EJECTED = 1u << 4,
        CAUSE_GROUND  = 1u << 5
    };
    std::array<float, NUM_INJURY_ZONES> injury{};
    // Protective gear: how much of an injury it takes away, 0..1. A blow counts for the part of the body that takes it, so
    // elbow pads do nothing for a hand; the jolt is the hard stop itself and the belt, where a helmet is no help. Gear changes
    // injuries only, never how the body moves.
    struct Gear
    {
        std::array<float, NUM_NODES> blow{};
        std::array<float, NUM_INJURY_ZONES> jolt{};
        int key = 0;              // of whoever dressed him, 0 = nothing on
    } gear;
    std::array<float, NUM_INJURY_ZONES> bareInjury{};      // the same hits without the gear
    float headPeakG = 0.0f;
    float chestPeakG = 0.0f;
    bool airbagCushioned = false;
    uint32_t injuryCauses = 0;
    // What the last tenths of a second did to the speed of the vehicle, m/s: that is how hard a hit is, not a peak of
    // the acceleration in one step. Then how dazed the person is, 0..1, and how long that still lasts.
    Ogre::Vector3 knock{0.0f, 0.0f, 0.0f};
    float daze = 0.0f;
    float hardestHit = 0.0f;      // since the person was seated
    float overTimer = 0.0f;       // s the vehicle has been on its side or roof
    bool loose = false;           // senseless and out of the belt: fell towards an open door
    // An open door beside the seat lets a limp person fall out. Looked up now and then.
    float doorLookTimer = 0.0f;
    bool doorOpen[2] = {false, false};      // left, right of the person

    // 12-node world-space positions (0.000 mm lag while driving, full 120 Hz Verlet once crashed/rolled!)
    std::array<Ogre::Vector3, NUM_NODES> pos;
    std::array<Ogre::Vector3, NUM_NODES> prevPos;
    std::array<float, NUM_NODES> invMass;

    // Verlet displacements refer to the previous substep, even when frame time changes.
    float verletDt = 1.0f / 120.0f;
    float stillTime = 0.0f;
    std::array<Ogre::Vector3, NUM_NODES> restingLocal;
    Ogre::Vector3 restingHeadFwd, restingHeadUp;

    // Smooth car-local inertial dynamics while seated & upright (zero turn orbit, zero jitter!)
    Ogre::Vector3 prevCarVel{0.0f, 0.0f, 0.0f};
    Ogre::Vector3 smoothedWorldAccel{0.0f, 0.0f, 0.0f};
    bool hasPrevCarVel = false;
    Ogre::Vector3 pelvisSway{0.0f, 0.0f, 0.0f};
    Ogre::Vector3 pelvisSwayVel{0.0f, 0.0f, 0.0f};
    Ogre::Vector3 chestSway{0.0f, 0.0f, 0.0f};
    Ogre::Vector3 chestSwayVel{0.0f, 0.0f, 0.0f};
    Ogre::Vector3 headSway{0.0f, 0.0f, 0.0f};
    Ogre::Vector3 headSwayVel{0.0f, 0.0f, 0.0f};
    float headPitchWhip = 0.0f;
    float headPitchVel = 0.0f;
    float headRollWhip = 0.0f;
    float headRollVel = 0.0f;
    float armFlailBlend = 0.0f;
    Ogre::Vector3 feetSway{0.0f, 0.0f, 0.0f};
    Ogre::Vector3 feetSwayVel{0.0f, 0.0f, 0.0f};
    // How much of the muscles a hit or a tumbling car has taken: 0 = sits and holds the wheel, 1 = thrown about like a doll.
    float shock = 0.0f;
    // A hand torn off what it held: 0 = holds, 1 = flies free. Then how long until it reaches back.
    float handOff[2] = {0.0f, 0.0f};
    bool handTorn[2] = {false, false};
    float handWait[2] = {0.0f, 0.0f};
    Ogre::Vector3 spin{0.0f, 0.0f, 0.0f};       // of the vehicle, rad/s in the world
    Ogre::Vector3 prevAxes[3];
    bool hasPrevAxes = false;

    // Live 6-DOF Head-Cam frame
    Ogre::Vector3 headPos{0.0f, 0.0f, 0.0f};
    Ogre::Vector3 headFwd{-1.0f, 0.0f, 0.0f};
    Ogre::Vector3 headUp{0.0f, 1.0f, 0.0f};
    Ogre::Vector3 seatWorldPos{0.0f, 0.0f, 0.0f};
    Ogre::Vector3 prevHeadFwd{-1.0f, 0.0f, 0.0f};
};

/// The bodies of vehicles as two boxes each, for small things that fall on them or are run into.
class VehicleHulls
{
public:
    explicit VehicleHulls(const std::vector<const Actor*>& actors);
    ~VehicleHulls();
    bool Inside(const Ogre::Vector3& p, float radius) const;
    void PushOut(Ogre::Vector3& p, Ogre::Vector3& prev, float radius, float dt) const;

private:
    struct Data;
    std::unique_ptr<Data> m_data;
};

// Auto-detect valid cabin seats (handles single-seat cranes/special equipment, 2-seat trucks & 4-seat sedans!)
std::vector<VehicleSeatInfo> DetectVehicleSeats(const Actor& actor);

/// Whether the game may seat a driver by itself: not in trailers and cargo, not where the file says `driver off`.
bool VehicleWantsDriver(const Actor& actor);

/// Steering wheel props, nearest to the driver first.
std::vector<SteeringWheelInfo> FindSteeringWheels(const Actor& actor);
// Props that move with commands (levers and joysticks): prop slot and the command keys.
std::vector<std::pair<int, std::vector<int>>> FindCommandProps(const Actor& actor);

/// The prop drawn as a gear lever (`source: shifterman1/2, shifterlin, autoshifterlin, sequential`).
struct GearLeverInfo
{
    int prop = -1;            // index in ar_prop_defs, -1 = none
    bool automatic = false;   // P-R-N-D selector
    Ogre::Vector3 knob;       // its handle in neutral, `nodes` coordinates
};
GearLeverInfo FindGearLever(const Actor& actor);
/// Value of a shifter animation source for the pose of ar_gear_lever; false for other sources.
bool GearLeverValue(const Actor& actor, const std::string& source, const float pose[4], float& value);
/// Moves points of the lever from their place in neutral to where they are now.
OccupantTransform ComputeGearLeverTransform(const Actor& actor, int prop, const float pose[4]);

/// Follows the cab when the section names `attach` nodes.
OccupantTransform ComputeOccupantTransform(const Actor& actor);
/// The same for a part of the vehicle carried by three nodes (handlebars).
OccupantTransform ComputeOccupantTransform(const Actor& actor, const int nodes[3]);
/// Canonical forward and up in the coordinates of the `nodes` section.
void GetOccupantAxes(const Actor& actor, Ogre::Vector3& forward, Ogre::Vector3& up);

// Initialize or re-seat a dummy cleanly into its target seat on the actor
void SeatCrashDummy(CrashDummy& dummy, const Actor& actor);

// Sample once per vehicle, before anyone can be ejected by the same hit.
void StepAirbags(Actor& actor, int index, const std::vector<CrashDummy>& passengers, float dt);

// Step dummy once per simulation batch (seated -> senseless in the belt after a very heavy crash -> or ejected ragdoll)
void StepCrashDummy(
    CrashDummy& dummy,
    const Actor* hostActor,
    const std::vector<std::unique_ptr<Actor>>& allActors,
    const TerrainHeightQuery* terrain,
    Collisions* collisions,
    float gravity,
    float batchDt);

} // namespace RoR
