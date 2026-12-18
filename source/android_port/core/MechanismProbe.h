/*
    This source file is part of Rixof (Rigs of Rods Android/Godot port)

    Rigs of Rods is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License version 3, as
    published by the Free Software Foundation.
*/

// Kinematic mechanism probe: actuates every command pair / rotator of an off-world copy of a truck for a
// fraction of a second (zero gravity, no terrain, engine running) and measures in which direction each key
// really moves the mechanism, in the actor's spawn frame (up = spawn up, forward = camera forward).
// The adaptive mechanism menu uses the result instead of naming conventions (e.g. an excavator stick
// cylinder extending pulls the arm IN; a track rotator's sign depends on the rotator axis).

#pragma once

#include "OgreMathCompat.h"

#include <cstdint>
#include <string>
#include <vector>

namespace RoR {

class Actor;

struct MechanismProbeDir
{
    bool  tested = false;   // key actuated by the probe
    bool  moved = false;    // something moved measurably relative to the base chassis
    // Rates over the measurement window (units per second of key hold), base-chassis frame.
    // Linear values describe the end effector (the most-moved nodes).
    float up = 0.0f;        // m/s, + = up
    float reach = 0.0f;     // m/s, horizontal distance from the slew axis (or cab) grows = "out"
    float extend = 0.0f;    // m/s, 3D distance of the end effector from the vehicle centre grows = "extend"
    float forward = 0.0f;   // m/s, + = vehicle forward
    float lateral = 0.0f;   // m/s, + = vehicle right
    float yaw = 0.0f;       // deg/s, rotation of the moving part about vehicle up, + = left (CCW seen from above)
    float pitch = 0.0f;     // deg/s, rotation in the vertical reach plane, + = outward-pointing parts turn up
    float drive = 0.0f;     // m/s, ground-contact nodes moving backward relative to the chassis = + (vehicle forward)
    float side = 0.0f;      // m, lateral position of the moving ground-contact nodes (− = left side), 0 = none
    float spread = 0.0f;    // m/s, mean distance of the moved nodes from their centroid (− = closing / clamping)
    float magnitude = 0.0f; // m/s, fastest node
};

struct MechanismProbePair
{
    int shortKey = 0;
    int longKey = 0;
    MechanismProbeDir s;    // short key
    MechanismProbeDir l;    // long key
};

struct MechanismProbeResult
{
    bool  ok = false;       // probe ran (pairs has one entry per Actor::ar_command_pairs entry)
    float ms = 0.0f;        // wall time of the probe (load + simulation)
    int   steps = 0;        // physics steps simulated
    std::vector<MechanismProbePair> pairs;
};

struct MechanismProbeOptions
{
    float stepScale = 1.0f;           // physics step = stepScale * PHYSICS_DT (keep 1: some rigs are unstable at 1000 Hz)
    float chunkSeconds = 0.02f;       // displacement checked every chunk
    float maxHoldSeconds = 0.25f;     // give up on keys that do not move by then
    float stallSeconds = 0.1f;        // stop early if nothing started moving by then (key at its stop)
    float targetDisplacement = 0.03f; // m: stop holding once some node moved this far relative to the base
    float minDisplacement = 0.004f;   // m: below this the key counts as "did not move"
    int   maxThreads = 4;             // ProbeMechanismsFromText: pairs are split over this many off-world copies
    std::vector<uint8_t> pairMask;    // ProbeMechanisms: probe only pairs with a non-zero entry (empty = all)
};

// Runs the probe on `a`, which must be a throw-away actor freshly loaded (spawn pose, not in a world).
// Motion of a live actor between two node snapshots (e.g. a command key held on terrain): same metrics as the
// probe, in the actor's current frame relative to its base chassis (trimmed rigid fit of the lowest nodes).
// `focus` (optional) limits the moving-part metrics to these nodes (e.g. the key's own cylinder joints, so a
// freely swinging tool does not dominate).
MechanismProbeDir MeasureActorMotion(const Actor& a, const std::vector<Ogre::Vector3>& before,
                                     const std::vector<Ogre::Vector3>& after, float seconds,
                                     const std::vector<int>& focus = {});

MechanismProbeResult ProbeMechanisms(Actor& a, const MechanismProbeOptions& opt = {});

// Loads an off-world copy from truck text and probes it.
MechanismProbeResult ProbeMechanismsFromText(const std::string& truckText, const std::string& filename,
                                             const std::string& sectionConfig, const std::string& torqueModels,
                                             const std::string& inertiaModels, const MechanismProbeOptions& opt = {});

} // namespace RoR
