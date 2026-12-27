/*
    This source file is part of Rigs of Rods Android Port (Rixof)
    The `occupants` section of a .truck file: seats, steering wheel, levers and hands of the people in the cab.
    Format: docs/OCCUPANTS.md
*/

#pragma once

#include "OgreMathCompat.h"

#include <string>
#include <vector>

namespace RoR {

// Side indices: 0 = left hand, 1 = right hand. Coordinates are those of the `nodes` section.

struct OccupantLeverAxis
{
    Ogre::Vector3 knob, pivot, axis;
    float degrees = 0.f;
    int keyPlus = 0, keyMinus = 0; // command numbers, 0 = none
    bool gear = false;             // "gear gear": moves when the driver changes gear
    bool gearAuto = false;         // "gear auto": P-R-N-D selector, moves when the direction changes
};

struct OccupantLever
{
    std::string name;
    int side = 0;
    std::vector<OccupantLeverAxis> axes;
};

// A fixed grip that moves with three nodes: motorcycle handlebars, a grab rail.
struct OccupantHold
{
    bool set = false;
    Ogre::Vector3 point, reach;
    int nodes[3] = {-1, -1, -1};
};

struct OccupantSeat
{
    enum Wheel { WHEEL_NONE, WHEEL_AUTO, WHEEL_MANUAL };
    enum Hands { HANDS_UNSET, HANDS_AUTO, HANDS_KNEES };

    std::string name;
    bool driver = false;
    Ogre::Vector3 hip;
    float recline = 0.f, yaw = 0.f, scale = 1.f;

    Hands hands = HANDS_UNSET;
    Wheel wheel = WHEEL_NONE;
    float wheelRadius = 0.f;       // 0 = measure the rim
    Ogre::Vector3 wheelCenter;     // WHEEL_MANUAL
    float wheelTilt = 0.f, wheelTurn = 0.f;

    // Clock positions on the rim; negative = not given, the defaults apply.
    float grip[2] = {-1.f, -1.f};
    float regrip[2][2][2] = {{{-1.f, -1.f}, {-1.f, -1.f}}, {{-1.f, -1.f}, {-1.f, -1.f}}}; // [side][cw, ccw][from, to]
    float regripTime = -1.f, regripLift = -1.f;

    std::vector<OccupantLever> levers;
    float leverReturn = -1.f;
    OccupantHold hold[2];
    bool hasLegs = false;
    Ogre::Vector3 legs[2];
    int pedalCount = 0;                         // gas, brake, clutch: where the ball of the foot presses
    Ogre::Vector3 pedals[3];
};

// Module coordinates follow the truck nodes. The cushion expands back towards its seat.
struct FrontalAirbag
{
    std::string seat;
    Ogre::Vector3 mount, size; // full width, height, reach in metres
    float tilt = 0.f;         // degrees upwards from the rearward direction
    int line = 0;
    bool driver = false;
};

struct AirbagDeployment
{
    int mask = 0;             // bit per module occupied at impact
    float age = 0.f;          // seconds of simulation, capped once the cloth settles
    float Pressure() const;
};

struct AirbagSensor
{
    Ogre::Vector3 velocity{0,0,0}, impulse{0,0,0};
    bool sampled = false;
};

struct OccupantSection
{
    struct Issue
    {
        int line = 0;
        std::string text;
    };

    struct Airbags
    {
        bool found = false;
        int version = 1;
        float threshold = 6.0f;
        std::vector<FrontalAirbag> modules;
        std::vector<Issue> issues;
    } airbags;

    bool found = false;
    int version = 0;               // 0 = not given
    bool driverOff = false;
    bool hasAttach = false;
    int attach[3] = {-1, -1, -1};
    std::vector<OccupantSeat> seats;
    std::vector<Issue> issues;     // skipped lines; the vehicle loads anyway
};

/// Takes the section out of a truck file. The returned text has empty lines in its place, so the main parser
/// never sees words it does not know and line numbers stay valid.
std::string ExtractOccupantSection(const std::string& truckText, OccupantSection& out);

/// Checks that need the finished vehicle: node numbers. Bad references are dropped and reported.
void ValidateOccupantNodes(OccupantSection& section, int nodeCount);

} // namespace RoR
