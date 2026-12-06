/*
    This source file is part of Rigs of Rods Android Port (Rixof)
    Rotation-Invariant Car-Local Seated Hybrid III Dummy Physics +
    120 Hz 12-Node In-Cabin Limp Ragdoll (crash & rollover!) +
    120 Hz World-Space Ejection Ragdoll with 2-Box OBB Vehicle Collision +
    Auto Seat Detector (including single-seat special equipment) & 6-DOF Head-Cam.
*/

#pragma once

#include "OgreMathCompat.h"

#include <array>
#include <memory>
#include <string>
#include <vector>

namespace RoR {

class Actor;
class Collisions;
class TerrainHeightQuery;

struct VehicleSeatInfo
{
    int slot = 0;            // 0=Driver, 1=Passenger, 2=Rear Left, 3=Rear Right
    std::string label;       // "Driver", "Passenger", "Rear Left", "Rear Right"
    Ogre::Vector3 localPos{0.0f, 0.0f, 0.0f}; // pelvis anchor in canonical vehicle frame (x=right, y=up, z=fwd)
    bool isSingleSeatCab = false;
    bool hasSteeringWheel = false;
    Ogre::Vector3 steerLocal{0.0f, 0.0f, 0.0f}; // steering wheel center (x=right, y=up, z=fwd)
};

struct CrashDummy
{
    static constexpr int NUM_NODES = 12;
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

    // Per-vehicle cabin interior bounds (for realistic in-cabin limp ragdoll containment!)
    Ogre::Vector3 cabMinLocal{-0.70f, -0.45f, -0.80f};
    Ogre::Vector3 cabMaxLocal{ 0.70f,  0.85f,  0.80f};
    bool hasCabinBounds = false;

    // Crash behavior mode:
    //   true  (DEFAULT) = goes limp ragdoll INSIDE the cabin on crash/rollover (never snaps back upright!)
    //   false           = ejects out of the car on heavy impact with full solid car OBB collision
    bool stayInCabin = true;
    bool ragdollInCabin = false;
    bool ejected = false;
    float ejectGraceTimer = 0.0f;
    float ejectExitTimer = 0.0f;  // brief windshield-exit pass for ejected mode
    float peakImpactG = 0.0f;

    // 12-node world-space positions (0.000 mm lag while driving, full 120 Hz Verlet once crashed/rolled!)
    std::array<Ogre::Vector3, NUM_NODES> pos;
    std::array<Ogre::Vector3, NUM_NODES> prevPos;
    std::array<float, NUM_NODES> invMass;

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

    // Live 6-DOF Head-Cam frame
    Ogre::Vector3 headPos{0.0f, 0.0f, 0.0f};
    Ogre::Vector3 headFwd{-1.0f, 0.0f, 0.0f};
    Ogre::Vector3 headUp{0.0f, 1.0f, 0.0f};
    Ogre::Vector3 seatWorldPos{0.0f, 0.0f, 0.0f};
    Ogre::Vector3 prevHeadFwd{-1.0f, 0.0f, 0.0f};
};

// Auto-detect valid cabin seats (handles single-seat cranes/special equipment, 2-seat trucks & 4-seat sedans!)
std::vector<VehicleSeatInfo> DetectVehicleSeats(const Actor& actor);

// Initialize or re-seat a dummy cleanly into its target seat on the actor
void SeatCrashDummy(CrashDummy& dummy, const Actor& actor);

// Step dummy once per simulation batch (seated -> limp in-cabin ragdoll on crash/rollover -> or ejected ragdoll!)
void StepCrashDummy(
    CrashDummy& dummy,
    const Actor* hostActor,
    const std::vector<std::unique_ptr<Actor>>& allActors,
    const TerrainHeightQuery* terrain,
    const Collisions* collisions,
    float gravity,
    float batchDt);

} // namespace RoR
