/*
    This source file is part of Rigs of Rods Android Port (Rixof)
    Rotation-Invariant Car-Local Seated Hybrid III Dummy Physics +
    120 Hz 12-Node In-Cabin Limp Ragdoll (crash & rollover!) +
    120 Hz World-Space Ejection Ragdoll with 2-Box OBB Vehicle Collision +
    Auto Seat Detector (including single-seat special equipment) & 6-DOF Head-Cam.
*/

#include "RoRDummy.h"
#include "RoRActor.h"
#include "Collisions.h"
#include "FlexBody.h"

#include <algorithm>
#include <array>
#include <cctype>
#include <cmath>
#include <limits>

namespace RoR {

namespace {

struct LiveActorFrame
{
    Ogre::Vector3 origin{0.0f, 0.0f, 0.0f};
    Ogre::Vector3 fwd{-1.0f, 0.0f, 0.0f};
    Ogre::Vector3 up{0.0f, 1.0f, 0.0f};
    Ogre::Vector3 right{0.0f, 0.0f, -1.0f};
};

inline Ogre::Vector3 ToLocal(const LiveActorFrame& f, const Ogre::Vector3& worldPt)
{
    const Ogre::Vector3 rel = worldPt - f.origin;
    return Ogre::Vector3(rel.dotProduct(f.right), rel.dotProduct(f.up), rel.dotProduct(f.fwd));
}

inline Ogre::Vector3 ToLocalDir(const LiveActorFrame& f, const Ogre::Vector3& worldVec)
{
    return Ogre::Vector3(worldVec.dotProduct(f.right), worldVec.dotProduct(f.up), worldVec.dotProduct(f.fwd));
}

inline Ogre::Vector3 ToWorld(const LiveActorFrame& f, const Ogre::Vector3& localPt)
{
    return f.origin + f.right * localPt.x + f.up * localPt.y + f.fwd * localPt.z;
}

inline Ogre::Vector3 ToWorldDir(const LiveActorFrame& f, const Ogre::Vector3& localDir)
{
    return f.right * localDir.x + f.up * localDir.y + f.fwd * localDir.z;
}

LiveActorFrame ComputeCanonicalInitFrame(const Actor& actor);

// Strictly SO(3) rotation-invariant & translation-invariant rigid chassis frame!
// Rejects any detached/torn-off orbit node against the coordinate-wise median (GetOrbitCenter) and
// reconstructs the exact unshifted canonical origin using each intact node's rest offset so
// reversing away from a detached door/wheel/panel NEVER drags seated occupants out of the cabin!
LiveActorFrame ComputeLiveActorFrame(const Actor& actor)
{
    LiveActorFrame f;
    f.fwd = actor.GetDirection();
    if (f.fwd.squaredLength() < 1e-5f) f.fwd = Ogre::Vector3(-1.0f, 0.0f, 0.0f);
    else f.fwd.normalise();

    f.up = actor.GetUp();
    if (f.up.squaredLength() < 1e-5f) f.up = Ogre::Vector3::UNIT_Y;
    else f.up.normalise();

    f.right = f.fwd.crossProduct(f.up);
    if (f.right.squaredLength() < 1e-5f) f.right = Ogre::Vector3(0.0f, 0.0f, -1.0f);
    else f.right.normalise();

    f.up = f.right.crossProduct(f.fwd).normalisedCopy();

    if (actor.ar_num_nodes > 0 && actor.ar_nodes)
    {
        if (!actor.ar_orbit_nodes.empty())
        {
            const Ogre::Vector3 med = actor.GetOrbitCenter();
            const bool hasInit = actor.ar_initial_node_positions.size() >= static_cast<size_t>(actor.ar_num_nodes);
            LiveActorFrame initF;
            if (hasInit)
                initF = ComputeCanonicalInitFrame(actor);

            Ogre::Vector3 sum = Ogre::Vector3::ZERO;
            int cnt = 0;
            for (NodeNum_t ni : actor.ar_orbit_nodes)
            {
                if (ni >= actor.ar_num_nodes) continue;
                const Ogre::Vector3& liveP = actor.ar_nodes[ni].AbsPosition;
                if (hasInit)
                {
                    const Ogre::Vector3 restLoc = ToLocal(initF, actor.ar_initial_node_positions[ni]);
                    const float maxDist = std::max(2.4f, restLoc.length() + 1.25f);
                    if (liveP.squaredDistance(med) > maxDist * maxDist)
                        continue; // Torn-off / detached node left behind at crash site!
                    sum += liveP - ToWorldDir(f, restLoc);
                }
                else
                {
                    if (liveP.squaredDistance(med) > 3.5f * 3.5f)
                        continue;
                    sum += liveP;
                }
                ++cnt;
            }
            if (cnt > 0) f.origin = sum / static_cast<float>(cnt);
            else f.origin = med;
        }
        else
        {
            f.origin = actor.GetPosition();
        }
    }

    return f;
}

Ogre::Vector3 ComputeActorVelocity(const Actor& actor)
{
    if (actor.ar_num_nodes <= 0 || !actor.ar_nodes)
        return Ogre::Vector3::ZERO;
    if (!actor.ar_orbit_nodes.empty())
    {
        const Ogre::Vector3 med = actor.GetOrbitCenter();
        Ogre::Vector3 sum = Ogre::Vector3::ZERO;
        int cnt = 0;
        for (NodeNum_t ni : actor.ar_orbit_nodes)
        {
            if (ni >= actor.ar_num_nodes) continue;
            if (actor.ar_nodes[ni].AbsPosition.squaredDistance(med) > 3.5f * 3.5f)
                continue;
            sum += actor.ar_nodes[ni].Velocity;
            ++cnt;
        }
        if (cnt > 0) return sum / static_cast<float>(cnt);
    }
    return actor.ar_nodes[0].Velocity;
}

LiveActorFrame ComputeCanonicalInitFrame(const Actor& actor)
{
    LiveActorFrame f;
    if (actor.ar_num_nodes <= 0 || actor.ar_initial_node_positions.size() < static_cast<size_t>(actor.ar_num_nodes))
        return ComputeLiveActorFrame(actor);

    if (!actor.ar_orbit_nodes.empty())
    {
        Ogre::Vector3 sum = Ogre::Vector3::ZERO;
        int cnt = 0;
        for (NodeNum_t ni : actor.ar_orbit_nodes)
        {
            if (ni < actor.ar_num_nodes)
            {
                sum += actor.ar_initial_node_positions[ni];
                ++cnt;
            }
        }
        if (cnt > 0) f.origin = sum / static_cast<float>(cnt);
    }
    else
    {
        Ogre::Vector3 sum = Ogre::Vector3::ZERO;
        for (int i = 0; i < actor.ar_num_nodes; ++i)
            sum += actor.ar_initial_node_positions[i];
        f.origin = sum / static_cast<float>(actor.ar_num_nodes);
    }

    if (actor.ar_main_camera_node_pos >= 0 && actor.ar_main_camera_node_pos < actor.ar_num_nodes &&
        actor.ar_main_camera_node_dir >= 0 && actor.ar_main_camera_node_dir < actor.ar_num_nodes)
    {
        Ogre::Vector3 d = actor.ar_main_camera_dir_corr *
            (actor.ar_initial_node_positions[actor.ar_main_camera_node_pos] -
             actor.ar_initial_node_positions[actor.ar_main_camera_node_dir]);
        if (d.squaredLength() > 1e-5f) f.fwd = d.normalisedCopy();
    }

    if (actor.ar_main_camera_node_pos >= 0 && actor.ar_main_camera_node_pos < actor.ar_num_nodes &&
        actor.ar_main_camera_node_roll >= 0 && actor.ar_main_camera_node_roll < actor.ar_num_nodes)
    {
        Ogre::Vector3 rollV = actor.ar_main_camera_dir_corr *
            (actor.ar_initial_node_positions[actor.ar_main_camera_node_pos] -
             actor.ar_initial_node_positions[actor.ar_main_camera_node_roll]);
        Ogre::Vector3 u = actor.ar_camera_up_sign * f.fwd.crossProduct(rollV);
        if (u.squaredLength() > 1e-5f)
        {
            u.normalise();
            if (u.y < 0.0f) u = -u;
            f.up = u;
        }
    }

    f.right = f.fwd.crossProduct(f.up);
    if (f.right.squaredLength() < 1e-5f) f.right = Ogre::Vector3(0.0f, 0.0f, -1.0f);
    else f.right.normalise();
    f.up = f.right.crossProduct(f.fwd).normalisedCopy();
    return f;
}

inline Ogre::Vector3 ClampVecLen(const Ogre::Vector3& v, float maxLen)
{
    const float l2 = v.squaredLength();
    if (l2 > maxLen * maxLen && l2 > 1e-8f)
        return v * (maxLen / std::sqrt(l2));
    return v;
}

inline void SolveDistanceConstraint(
    Ogre::Vector3& a, float invMassA,
    Ogre::Vector3& b, float invMassB,
    float restLen, float compliance = 1.0f)
{
    const float wSum = invMassA + invMassB;
    if (wSum <= 1e-6f) return;
    Ogre::Vector3 delta = b - a;
    const float len = delta.length();
    if (len <= 1e-5f) return;
    const float diff = (len - restLen) / len * compliance;
    a += delta * (diff * (invMassA / wSum));
    b -= delta * (diff * (invMassB / wSum));
}

inline void SolveMinDistance(
    Ogre::Vector3& a, float invMassA,
    Ogre::Vector3& b, float invMassB,
    float minLen, float stiffness = 0.7f)
{
    const float wSum = invMassA + invMassB;
    if (wSum <= 1e-6f) return;
    Ogre::Vector3 delta = b - a;
    const float len = delta.length();
    if (len <= 1e-5f || len >= minLen) return;
    const float diff = (len - minLen) / len * stiffness;
    a += delta * (diff * (invMassA / wSum));
    b -= delta * (diff * (invMassB / wSum));
}

inline void SolveMaxDistance(
    Ogre::Vector3& a, float invMassA,
    Ogre::Vector3& b, float invMassB,
    float maxLen, float stiffness = 0.9f)
{
    const float wSum = invMassA + invMassB;
    if (wSum <= 1e-6f) return;
    Ogre::Vector3 delta = b - a;
    const float len = delta.length();
    if (len <= maxLen || len <= 1e-5f) return;
    const float diff = (len - maxLen) / len * stiffness;
    a += delta * (diff * (invMassA / wSum));
    b -= delta * (diff * (invMassB / wSum));
}

Ogre::Vector3 InitNodePos(const Actor& actor, int i)
{
    return actor.ar_initial_node_positions.size() >= static_cast<size_t>(actor.ar_num_nodes)
        ? actor.ar_initial_node_positions[i] : actor.ar_nodes[i].AbsPosition;
}

LiveActorFrame NodeFrame(const Ogre::Vector3& origin, const Ogre::Vector3& onX, const Ogre::Vector3& onY)
{
    LiveActorFrame f;
    f.origin = origin;
    f.right = (onX - origin).normalisedCopy();
    f.fwd = f.right.crossProduct(onY - origin).normalisedCopy();
    f.up = f.fwd.crossProduct(f.right).normalisedCopy();
    return f;
}

// The canonical vehicle frame as it is now. With `attach` nodes it rides on them (a slewing cab).
LiveActorFrame ComputeOccupantLiveFrame(const Actor& actor)
{
    const OccupantSection& s = actor.ar_occupants;
    if (!s.found || !s.hasAttach) return ComputeLiveActorFrame(actor);
    const int* n = s.attach;
    const LiveActorFrame rest = NodeFrame(InitNodePos(actor, n[0]), InitNodePos(actor, n[1]), InitNodePos(actor, n[2]));
    const LiveActorFrame now = NodeFrame(actor.ar_nodes[n[0]].AbsPosition, actor.ar_nodes[n[1]].AbsPosition, actor.ar_nodes[n[2]].AbsPosition);
    const LiveActorFrame canon = ComputeCanonicalInitFrame(actor);
    LiveActorFrame f;
    f.origin = ToWorld(now, ToLocal(rest, canon.origin));
    f.right = ToWorldDir(now, ToLocalDir(rest, canon.right));
    f.up = ToWorldDir(now, ToLocalDir(rest, canon.up));
    f.fwd = ToWorldDir(now, ToLocalDir(rest, canon.fwd));
    return f;
}

// Turns a vehicle frame about the seat, so "forward" is where the person faces. The seat keeps its coordinates.
LiveActorFrame TurnToSeat(LiveActorFrame f, const CrashDummy& dummy)
{
    if (dummy.yawDeg == 0.0f) return f;
    const Ogre::Vector3 eff = dummy.baseSeatLocal + dummy.manualOffset;
    const Ogre::Vector3 seat = ToWorld(f, eff);
    const float a = dummy.yawDeg * 0.017453293f;
    const Ogre::Vector3 fwd = f.fwd * std::cos(a) - f.right * std::sin(a); // + turns left
    f.right = f.right * std::cos(a) + f.fwd * std::sin(a);
    f.fwd = fwd;
    f.origin = seat - (f.right * eff.x + f.up * eff.y + f.fwd * eff.z);
    return f;
}

LiveActorFrame SeatFrame(const CrashDummy& dummy, const Actor& actor)
{
    return TurnToSeat(ComputeOccupantLiveFrame(actor), dummy);
}

void SolveRagdollAnatomicalConstraints(CrashDummy& dummy)
{
    const float k = dummy.bodyScale / DUMMY_BODY_SCALE;
    auto& P = dummy.pos;
    const auto& W = dummy.invMass;
    SolveDistanceConstraint(P[0], W[0], P[1], W[1], 0.28f * k, 1.0f);
    SolveDistanceConstraint(P[1], W[1], P[2], W[2], 0.135f * k, 1.0f);
    SolveDistanceConstraint(P[2], W[2], P[3], W[3], 0.135f * k, 1.0f);
    SolveMinDistance(P[0], W[0], P[2], W[2], 0.37f * k, 0.85f);
    SolveMinDistance(P[1], W[1], P[3], W[3], 0.23f * k, 0.90f);
    // Keep spine & torso structurally solid so an unbelted body cannot fold 180 deg like liquid.
    SolveMinDistance(P[0], W[0], P[3], W[3], 0.44f * k, 0.85f);

    SolveDistanceConstraint(P[1], W[1], P[4], W[4], 0.29f * k, 0.98f);
    SolveDistanceConstraint(P[4], W[4], P[5], W[5], 0.24f * k, 0.98f);
    SolveDistanceConstraint(P[1], W[1], P[6], W[6], 0.29f * k, 0.98f);
    SolveDistanceConstraint(P[6], W[6], P[7], W[7], 0.24f * k, 0.98f);
    SolveMinDistance(P[4], W[4], P[6], W[6], 0.31f * k, 0.65f);
    SolveMinDistance(P[2], W[2], P[4], W[4], 0.16f * k, 0.55f);
    SolveMinDistance(P[2], W[2], P[6], W[6], 0.16f * k, 0.55f);

    SolveDistanceConstraint(P[0], W[0], P[8], W[8], 0.38f * k, 0.98f);
    SolveDistanceConstraint(P[8], W[8], P[9], W[9], 0.37f * k, 0.98f);
    SolveDistanceConstraint(P[0], W[0], P[10], W[10], 0.38f * k, 0.98f);
    SolveDistanceConstraint(P[10], W[10], P[11], W[11], 0.37f * k, 0.98f);
    // Prevent torso collapsing through thighs/knees and keep shins folded naturally.
    SolveMinDistance(P[1], W[1], P[8], W[8], 0.30f * k, 0.72f);
    SolveMinDistance(P[1], W[1], P[10], W[10], 0.30f * k, 0.72f);
    SolveMinDistance(P[0], W[0], P[9], W[9], 0.29f * k, 0.90f);
    SolveMinDistance(P[0], W[0], P[11], W[11], 0.29f * k, 0.90f);
    SolveMinDistance(P[8], W[8], P[10], W[10], 0.20f * k, 0.60f);
    SolveMaxDistance(P[8], W[8], P[10], W[10], 0.48f * k, 0.65f);
}

void UpdateRagdollHeadOrientation(CrashDummy& dummy)
{
    dummy.headPos = dummy.pos[CrashDummy::N_HEAD];
    Ogre::Vector3 spineUp = dummy.pos[CrashDummy::N_HEAD] - dummy.pos[CrashDummy::N_NECK];
    if (spineUp.squaredLength() < 1e-5f) spineUp = Ogre::Vector3::UNIT_Y;
    else spineUp.normalise();

    Ogre::Vector3 shLine = dummy.pos[CrashDummy::N_R_ELBOW] - dummy.pos[CrashDummy::N_L_ELBOW];
    Ogre::Vector3 ragFwd = spineUp.crossProduct(shLine);
    if (ragFwd.squaredLength() < 1e-4f)
        ragFwd = dummy.prevHeadFwd - spineUp * dummy.prevHeadFwd.dotProduct(spineUp);
    if (ragFwd.squaredLength() > 1e-5f) ragFwd.normalise();
    else ragFwd = dummy.prevHeadFwd;

    if (ragFwd.dotProduct(dummy.prevHeadFwd) < -0.35f)
        ragFwd = -ragFwd;
    Ogre::Vector3 hFwd = (dummy.prevHeadFwd * 0.78f + ragFwd * 0.22f);
    hFwd -= spineUp * hFwd.dotProduct(spineUp);
    if (hFwd.squaredLength() < 1e-5f) hFwd = dummy.prevHeadFwd;
    else hFwd.normalise();

    Ogre::Vector3 hRight = hFwd.crossProduct(spineUp);
    if (hRight.squaredLength() < 1e-5f) hRight = Ogre::Vector3::UNIT_X;
    else hRight.normalise();
    Ogre::Vector3 hUp = hRight.crossProduct(hFwd).normalisedCopy();

    dummy.headFwd = hFwd;
    dummy.headUp = hUp;
    dummy.prevHeadFwd = hFwd;
}

// Accurate 2-box oriented hull in live vehicle space for ejected ragdoll external collision:
struct VehicleHullOBB
{
    int actorIdx = -1;
    LiveActorFrame frame;
    Ogre::Vector3 vel{0.0f, 0.0f, 0.0f};
    Ogre::Vector3 worldMin{0.0f, 0.0f, 0.0f};
    Ogre::Vector3 worldMax{0.0f, 0.0f, 0.0f};
    Ogre::Vector3 lowerMin{0.0f, 0.0f, 0.0f};
    Ogre::Vector3 lowerMax{0.0f, 0.0f, 0.0f};
    bool hasUpper = false;
    Ogre::Vector3 upperMin{0.0f, 0.0f, 0.0f};
    Ogre::Vector3 upperMax{0.0f, 0.0f, 0.0f};
};

bool BuildVehicleHullOBB(int actorIdx, const Actor& actor, VehicleHullOBB& out)
{
    if (actor.ar_num_nodes <= 0 || !actor.ar_nodes)
        return false;

    out.actorIdx = actorIdx;
    out.frame = ComputeLiveActorFrame(actor);
    out.vel = ComputeActorVelocity(actor);
    out.worldMin = actor.ar_bounding_box.getMinimum();
    out.worldMax = actor.ar_bounding_box.getMaximum();

    float minX = 1e9f, maxX = -1e9f;
    float minY = 1e9f, maxY = -1e9f;
    float minZ = 1e9f, maxZ = -1e9f;
    int bodyCnt = 0;

    for (int i = 0; i < actor.ar_num_nodes; ++i)
    {
        if (actor.ar_nodes[i].nd_tyre_node || actor.ar_nodes[i].nd_rim_node || actor.ar_nodes[i].nd_cinecam_node)
            continue;
        const Ogre::Vector3 lp = ToLocal(out.frame, actor.ar_nodes[i].AbsPosition);
        minX = std::min(minX, lp.x); maxX = std::max(maxX, lp.x);
        minY = std::min(minY, lp.y); maxY = std::max(maxY, lp.y);
        minZ = std::min(minZ, lp.z); maxZ = std::max(maxZ, lp.z);
        ++bodyCnt;
    }
    if (bodyCnt < 4)
        return false;

    const float h = std::max(0.45f, maxY - minY);
    const float beltY = minY + h * 0.56f;

    out.lowerMin = Ogre::Vector3(minX, minY, minZ);
    out.lowerMax = Ogre::Vector3(maxX, beltY, maxZ);

    float uMinX = 1e9f, uMaxX = -1e9f;
    float uMinZ = 1e9f, uMaxZ = -1e9f;
    float uMaxY = beltY;
    int upperCnt = 0;
    for (int i = 0; i < actor.ar_num_nodes; ++i)
    {
        if (actor.ar_nodes[i].nd_tyre_node || actor.ar_nodes[i].nd_rim_node || actor.ar_nodes[i].nd_cinecam_node)
            continue;
        const Ogre::Vector3 lp = ToLocal(out.frame, actor.ar_nodes[i].AbsPosition);
        if (lp.y >= beltY - 0.04f)
        {
            uMinX = std::min(uMinX, lp.x); uMaxX = std::max(uMaxX, lp.x);
            uMinZ = std::min(uMinZ, lp.z); uMaxZ = std::max(uMaxZ, lp.z);
            uMaxY = std::max(uMaxY, lp.y);
            ++upperCnt;
        }
    }
    if (upperCnt >= 4 && (uMaxY - beltY) > 0.14f)
    {
        out.hasUpper = true;
        out.upperMin = Ogre::Vector3(uMinX, beltY - 0.03f, uMinZ);
        out.upperMax = Ogre::Vector3(uMaxX, uMaxY, uMaxZ);
    }
    else
    {
        out.hasUpper = false;
    }
    return true;
}

bool CollideNodeWithLocalBox(
    Ogre::Vector3& worldP,
    Ogre::Vector3& worldPrevP,
    float radius,
    const LiveActorFrame& vf,
    const Ogre::Vector3& vehVel,
    const Ogre::Vector3& boxMin,
    const Ogre::Vector3& boxMax,
    float dt,
    bool preferTopSurface)
{
    Ogre::Vector3 lp = ToLocal(vf, worldP);
    const Ogre::Vector3 bMin = boxMin - Ogre::Vector3(radius, radius, radius);
    const Ogre::Vector3 bMax = boxMax + Ogre::Vector3(radius, radius, radius);

    if (lp.x <= bMin.x || lp.x >= bMax.x ||
        lp.y <= bMin.y || lp.y >= bMax.y ||
        lp.z <= bMin.z || lp.z >= bMax.z)
        return false;

    const float dx0 = lp.x - bMin.x;
    const float dx1 = bMax.x - lp.x;
    const float dy0 = lp.y - bMin.y;
    const float dy1 = bMax.y - lp.y;
    const float dz0 = lp.z - bMin.z;
    const float dz1 = bMax.z - lp.z;

    float m = dx0;
    int axis = 0;
    if (dx1 < m) { m = dx1; axis = 1; }
    if (dy0 < m) { m = dy0; axis = 2; }
    if (dy1 < m) { m = dy1; axis = 3; }
    if (dz0 < m) { m = dz0; axis = 4; }
    if (dz1 < m) { m = dz1; axis = 5; }

    if (preferTopSurface && dy1 < 0.28f && dy1 <= m + 0.12f)
        axis = 3;

    Ogre::Vector3 localNorm = Ogre::Vector3::ZERO;
    if (axis == 0)      { lp.x = bMin.x; localNorm = Ogre::Vector3(-1.0f,  0.0f,  0.0f); }
    else if (axis == 1) { lp.x = bMax.x; localNorm = Ogre::Vector3( 1.0f,  0.0f,  0.0f); }
    else if (axis == 2) { lp.y = bMin.y; localNorm = Ogre::Vector3( 0.0f, -1.0f,  0.0f); }
    else if (axis == 3) { lp.y = bMax.y; localNorm = Ogre::Vector3( 0.0f,  1.0f,  0.0f); }
    else if (axis == 4) { lp.z = bMin.z; localNorm = Ogre::Vector3( 0.0f,  0.0f, -1.0f); }
    else                { lp.z = bMax.z; localNorm = Ogre::Vector3( 0.0f,  0.0f,  1.0f); }

    const Ogre::Vector3 preVel = (worldP - worldPrevP) / dt;
    worldP = ToWorld(vf, lp);
    const Ogre::Vector3 nWorld = ToWorldDir(vf, localNorm).normalisedCopy();

    Ogre::Vector3 vRel = preVel - vehVel;
    const float vn = vRel.dotProduct(nWorld);
    if (vn < 0.0f)
    {
        const Ogre::Vector3 vNorm = nWorld * vn;
        const Ogre::Vector3 vTan = vRel - vNorm;
        vRel = vTan * 0.72f - vNorm * 0.22f;
    }
    else
    {
        vRel *= 0.88f;
    }
    const Ogre::Vector3 newVel = vehVel + vRel;
    worldPrevP = worldP - newVel * dt;
    return true;
}

// Keep a limp in-cabin ragdoll node strictly INSIDE the live moving/rolling cabin walls, roof, floor & windshield!
// Uses PRE-CLAMP velocity relative to the moving vehicle so there is ZERO phantom bounce!
void ConfineNodeInsideCabin(
    Ogre::Vector3& worldP,
    Ogre::Vector3& worldPrevP,
    float radius,
    const LiveActorFrame& vf,
    const Ogre::Vector3& vehVel,
    const Ogre::Vector3& cabMin,
    const Ogre::Vector3& cabMax,
    float dt,
    float grip = 0.65f)
{
    const Ogre::Vector3 preVel = (worldP - worldPrevP) / dt;
    Ogre::Vector3 lp = ToLocal(vf, worldP);

    const float minX = cabMin.x + radius;
    const float maxX = std::max(minX + 0.04f, cabMax.x - radius);
    const float minY = cabMin.y + radius;
    const float maxY = std::max(minY + 0.04f, cabMax.y - radius);
    const float minZ = cabMin.z + radius;
    const float maxZ = std::max(minZ + 0.04f, cabMax.z - radius);

    Ogre::Vector3 inNorm = Ogre::Vector3::ZERO;
    bool hit = false;
    if (lp.x < minX) { lp.x = minX; inNorm.x += 1.0f; hit = true; }
    if (lp.x > maxX) { lp.x = maxX; inNorm.x -= 1.0f; hit = true; }
    if (lp.y < minY) { lp.y = minY; inNorm.y += 1.0f; hit = true; }
    if (lp.y > maxY) { lp.y = maxY; inNorm.y -= 1.0f; hit = true; }
    if (lp.z < minZ) { lp.z = minZ; inNorm.z += 1.0f; hit = true; }
    if (lp.z > maxZ) { lp.z = maxZ; inNorm.z -= 1.0f; hit = true; }

    if (!hit)
        return;

    worldP = ToWorld(vf, lp);
    if (inNorm.squaredLength() > 1e-5f) inNorm.normalise();
    const Ogre::Vector3 nWorld = ToWorldDir(vf, inNorm).normalisedCopy();

    Ogre::Vector3 vRel = preVel - vehVel;
    const float vn = vRel.dotProduct(nWorld);
    if (vn < 0.0f)
    {
        const Ogre::Vector3 vNorm = nWorld * vn;
        const Ogre::Vector3 vTan = vRel - vNorm;
        // Soft inelastic interior collision + strong friction so limp body slumps realistically on dash/roof/door!
        vRel = vTan * grip - vNorm * 0.14f;
    }
    else
    {
        vRel *= 0.85f;
    }
    worldPrevP = worldP - (vehVel + vRel) * dt;
}

// Which doors next to this seat stand open.
void LookForOpenDoors(CrashDummy& dummy, const Actor& actor, const LiveActorFrame& f)
{
    // An open door has no lock: torn off or slapped back in the crash, it still does not hold anybody.
    const Ogre::Vector3 seat = dummy.baseSeatLocal + dummy.manualOffset;
    for (const auto& part : actor.GetInteractiveParts())
    {
        std::string name = part.id + " " + part.label;
        std::transform(name.begin(), name.end(), name.begin(), [](unsigned char c) { return static_cast<char>(std::tolower(c)); });
        if (!part.isOpen || name.find("door") == std::string::npos)
            continue;
        const Ogre::Vector3 at = ToLocal(f, part.worldPos) - seat;
        if (std::abs(at.z) < 1.1f && std::abs(at.x) > 0.2f && std::abs(at.x) < 1.6f)
            dummy.doorOpen[at.x > 0.0f] = true;
    }
}

// On the side or the roof with a door open beside him: the belt lets go.
bool FallsToDoor(CrashDummy& dummy, const Actor& actor, const LiveActorFrame& f, float batchDt)
{
    dummy.doorLookTimer -= batchDt;
    if (dummy.overTimer > 0.25f && !dummy.loose && dummy.doorLookTimer <= 0.0f)
    {
        dummy.doorLookTimer = 0.15f;
        dummy.doorOpen[0] = dummy.doorOpen[1] = false;
        LookForOpenDoors(dummy, actor, f);
        dummy.loose = dummy.doorOpen[0] || dummy.doorOpen[1];
    }
    return dummy.loose;
}

void ComputeCabinBoundsForDummy(CrashDummy& dummy, const Actor& actor)
{
    const LiveActorFrame initF = TurnToSeat(ComputeCanonicalInitFrame(actor), dummy);
    auto getNodeInitPos = [&](int idx) { return InitNodePos(actor, idx); };

    const Ogre::Vector3 eff = dummy.baseSeatLocal + dummy.manualOffset;
    float cabMinX = 1e9f, cabMaxX = -1e9f;
    float cabRoofY = -1e9f;
    int cnt = 0;
    for (int i = 0; i < actor.ar_num_nodes; ++i)
    {
        if (actor.ar_nodes[i].nd_tyre_node || actor.ar_nodes[i].nd_rim_node || actor.ar_nodes[i].nd_cinecam_node)
            continue;
        const Ogre::Vector3 lp = ToLocal(initF, getNodeInitPos(i));
        if (std::abs(lp.z - eff.z) <= 0.85f && lp.y >= eff.y - 0.40f && lp.y <= eff.y + 1.25f)
        {
            cabMinX = std::min(cabMinX, lp.x);
            cabMaxX = std::max(cabMaxX, lp.x);
            if (std::abs(lp.x - eff.x) <= 0.70f)
                cabRoofY = std::max(cabRoofY, lp.y);
            ++cnt;
        }
    }

    const bool isCabinSeat = (!actor.GetBike().on && !actor.IsOpenCockpit() && !dummy.customSeat && dummy.manualOffset.length() < 0.40f);
    if (cnt >= 4 && cabRoofY > eff.y + 0.45f)
    {
        dummy.cabMinLocal = Ogre::Vector3(
            std::min(eff.x - 0.24f, cabMinX + 0.12f),
            eff.y - 0.36f,
            eff.z - 0.24f);
        dummy.cabMaxLocal = Ogre::Vector3(
            std::max(eff.x + 0.24f, cabMaxX - 0.12f),
            std::max(eff.y + 0.64f, cabRoofY - 0.10f),
            eff.z + 0.42f);
        dummy.hasCabinBounds = isCabinSeat;
    }
    else
    {
        // Always guarantee clean interior cab bounds for standard seats (e.g. single-seat crane with sparse cab nodes!)
        dummy.cabMinLocal = Ogre::Vector3(eff.x - 0.46f, eff.y - 0.36f, eff.z - 0.24f);
        dummy.cabMaxLocal = Ogre::Vector3(eff.x + 0.46f, eff.y + 0.68f, eff.z + 0.42f);
        dummy.hasCabinBounds = isCabinSeat;
    }
    // The file says where the person sits: the head has room there whatever the nodes suggest.
    if (dummy.anchorHip)
    {
        // The outermost nodes are the skin of the body. The door panel is nearer: about a shoulder from the seat.
        constexpr float DOOR = 0.34f;
        const float middle = cnt >= 4 ? (cabMinX + cabMaxX) * 0.5f : eff.x;
        const float side = std::abs(eff.x - middle);
        if (side > 0.15f)      // two abreast: the same on the far side, a limp person can fall across
        {
            dummy.cabMinLocal.x = std::max(dummy.cabMinLocal.x, middle - side - DOOR);
            dummy.cabMaxLocal.x = std::min(dummy.cabMaxLocal.x, middle + side + DOOR);
        }
        dummy.cabMaxLocal.y = std::max(dummy.cabMaxLocal.y, eff.y + 0.72f * dummy.bodyScale / DUMMY_BODY_SCALE);
    }
}

enum class SeatHold { BELT, NO_BELT, HANDLEBAR };

SeatHold HoldOfSeat(const CrashDummy& dummy, const Actor& actor)
{
    // Both people ride on the same open saddle, even if only the driver has grips.
    if (actor.GetBike().on) return SeatHold::HANDLEBAR;
    if (dummy.anchorHip)
        for (const auto& seat : actor.ar_occupants.seats)
            if (seat.name == dummy.seatLabel && seat.hold[0].set && seat.hold[1].set)
                return SeatHold::HANDLEBAR;
    if (actor.IsOpenCockpit()) return SeatHold::NO_BELT;
    return dummy.stayInCabin && dummy.hasCabinBounds ? SeatHold::BELT : SeatHold::NO_BELT;
}

inline float Smooth(float x)
{
    x = std::clamp(x, 0.0f, 1.0f);
    return x * x * (3.0f - 2.0f * x);
}

// Hips, chest, neck and head in the seat, with the sway of the moment.
void SeatedSpine(const CrashDummy& dummy, Ogre::Vector3& pLoc, Ogre::Vector3& cLoc, Ogre::Vector3& nLoc, Ogre::Vector3& hLoc)
{
    const Ogre::Vector3 effLocal = dummy.baseSeatLocal + dummy.manualOffset;
    const Ogre::Vector3 back(0.0f, 0.28f, -0.07f), neck(0.0f, 0.27f, 0.02f);
    // A back does not get longer when it is thrown forward: it bends in the hips, the neck above the chest.
    pLoc = effLocal + dummy.pelvisSway;
    cLoc = pLoc + (back + dummy.chestSway - dummy.pelvisSway).normalisedCopy() * back.length();
    hLoc = cLoc + (neck + dummy.headSway).normalisedCopy() * neck.length();
    Ogre::Vector3 hRest = effLocal + back + neck;

    if (dummy.hasCabinBounds)
    {
        cLoc.x = std::clamp(cLoc.x, dummy.cabMinLocal.x + 0.06f, dummy.cabMaxLocal.x - 0.06f);
        cLoc.y = std::clamp(cLoc.y, effLocal.y + 0.18f, dummy.cabMaxLocal.y - 0.24f);
        cLoc.z = std::clamp(cLoc.z, dummy.cabMinLocal.z, dummy.cabMaxLocal.z - 0.14f);
        for (Ogre::Vector3* h : {&hLoc, &hRest})
        {
            h->x = std::clamp(h->x, dummy.cabMinLocal.x + 0.02f, dummy.cabMaxLocal.x - 0.02f);
            h->y = std::clamp(h->y, effLocal.y + 0.38f, dummy.cabMaxLocal.y - 0.06f);
            h->z = std::clamp(h->z, dummy.cabMinLocal.z - 0.02f, dummy.cabMaxLocal.z);
        }
    }
    nLoc = cLoc + (hLoc - cLoc) * 0.48f;

    const float k = dummy.bodyScale / DUMMY_BODY_SCALE;
    if (k != 1.0f || dummy.reclineDeg != 0.0f)
    {
        const float a = dummy.reclineDeg * 0.017453293f, cs = std::cos(a), sn = std::sin(a);
        const Ogre::Vector3 fix = dummy.anchorHip ? pLoc : hRest;
        for (Ogre::Vector3* p : {&pLoc, &cLoc, &nLoc, &hLoc})
        {
            const Ogre::Vector3 d = (*p - fix) * k;
            *p = fix + Ogre::Vector3(d.x, d.y * cs + d.z * sn, d.z * cs - d.y * sn);
        }
    }
}

void ComposeSeatedNodes(CrashDummy& dummy, const Actor& actor, const LiveActorFrame& f)
{
    const Ogre::Vector3 effLocal = dummy.baseSeatLocal + dummy.manualOffset;
    const Ogre::Vector3 seatW = ToWorld(f, effLocal);
    dummy.seatWorldPos = seatW;

    Ogre::Vector3 pLoc, cLoc, nLoc, hLoc;
    SeatedSpine(dummy, pLoc, cLoc, nLoc, hLoc);
    const float k = dummy.bodyScale / DUMMY_BODY_SCALE;
    const Ogre::Vector3 hip = pLoc - dummy.pelvisSway; // legs start here

    dummy.pos[CrashDummy::N_PELVIS] = ToWorld(f, pLoc);
    dummy.pos[CrashDummy::N_CHEST]  = ToWorld(f, cLoc);
    dummy.pos[CrashDummy::N_NECK]   = ToWorld(f, nLoc);
    dummy.pos[CrashDummy::N_HEAD]   = ToWorld(f, hLoc);

    const Ogre::Vector3 lKneeLoc = hip + Ogre::Vector3(-0.12f, 0.02f, 0.36f) * k + dummy.pelvisSway * 0.30f + dummy.feetSway * 0.35f;
    const Ogre::Vector3 rKneeLoc = hip + Ogre::Vector3( 0.12f, 0.02f, 0.36f) * k + dummy.pelvisSway * 0.30f + dummy.feetSway * 0.40f;
    // A body that grew around the head keeps its feet on the floor of the vehicle.
    const float footK = dummy.anchorHip ? k : 1.0f;
    Ogre::Vector3 lFootLoc = effLocal + Ogre::Vector3(-0.12f, -0.31f, 0.50f) * footK;
    Ogre::Vector3 rFootLoc = effLocal + Ogre::Vector3( 0.12f, -0.31f, 0.50f) * footK;
    if (dummy.hasFeet)
    {
        const Ogre::Vector3 ankle(0.0f, 0.02f, 0.0f);
        lFootLoc = dummy.feetLocal[0] + dummy.manualOffset + ankle;
        rFootLoc = dummy.feetLocal[1] + dummy.manualOffset + ankle;
    }
    lFootLoc += dummy.feetSway;
    rFootLoc += Ogre::Vector3(dummy.feetSway.x * 0.8f, dummy.feetSway.y * 0.85f, dummy.feetSway.z * 1.15f);
    dummy.pos[CrashDummy::N_L_KNEE] = ToWorld(f, lKneeLoc);
    dummy.pos[CrashDummy::N_R_KNEE] = ToWorld(f, rKneeLoc);
    dummy.pos[CrashDummy::N_L_FOOT] = ToWorld(f, lFootLoc);
    dummy.pos[CrashDummy::N_R_FOOT] = ToWorld(f, rFootLoc);

    const float flail = std::clamp(dummy.armFlailBlend, 0.0f, 1.0f);
    if (dummy.hasSteeringWheel)
    {
        const float steerAngle = std::clamp(actor.ar_hydro_dir_state, -1.0f, 1.0f) * 1.45f;
        const float cs = std::cos(steerAngle);
        const float sn = std::sin(steerAngle);
        const Ogre::Vector3 sLoc = dummy.steerLocal + dummy.manualOffset;
        const float rimR = 0.160f;
        const Ogre::Vector3 lGrip = sLoc + Ogre::Vector3(-cs * rimR,  sn * rimR, -0.02f);
        const Ogre::Vector3 rGrip = sLoc + Ogre::Vector3( cs * rimR, -sn * rimR, -0.02f);

        Ogre::Vector3 lFlail = cLoc + Ogre::Vector3(-0.24f, 0.08f, 0.38f) + dummy.headSway * 0.6f;
        Ogre::Vector3 rFlail = cLoc + Ogre::Vector3( 0.24f, 0.08f, 0.38f) + dummy.headSway * 0.6f;
        if (dummy.hasCabinBounds)
        {
            lFlail.x = std::clamp(lFlail.x, dummy.cabMinLocal.x, dummy.cabMaxLocal.x);
            rFlail.x = std::clamp(rFlail.x, dummy.cabMinLocal.x, dummy.cabMaxLocal.x);
            lFlail.z = std::min(lFlail.z, dummy.cabMaxLocal.z);
            rFlail.z = std::min(rFlail.z, dummy.cabMaxLocal.z);
        }

        const Ogre::Vector3 lHandLoc = lGrip + (lFlail - lGrip) * flail;
        const Ogre::Vector3 rHandLoc = rGrip + (rFlail - rGrip) * flail;

        const Ogre::Vector3 lSh = cLoc + Ogre::Vector3(-0.17f, 0.08f, 0.0f);
        const Ogre::Vector3 rSh = cLoc + Ogre::Vector3( 0.17f, 0.08f, 0.0f);
        const Ogre::Vector3 lElbLoc = 0.5f * (lSh + lHandLoc) + Ogre::Vector3(-0.07f, -0.10f, -0.02f);
        const Ogre::Vector3 rElbLoc = 0.5f * (rSh + rHandLoc) + Ogre::Vector3( 0.07f, -0.10f, -0.02f);

        dummy.pos[CrashDummy::N_L_ELBOW] = ToWorld(f, lElbLoc);
        dummy.pos[CrashDummy::N_L_HAND]  = ToWorld(f, lHandLoc);
        dummy.pos[CrashDummy::N_R_ELBOW] = ToWorld(f, rElbLoc);
        dummy.pos[CrashDummy::N_R_HAND]  = ToWorld(f, rHandLoc);
    }
    else
    {
        const Ogre::Vector3 lRest = effLocal + Ogre::Vector3(-0.15f, 0.07f, 0.27f) + dummy.chestSway * 0.45f;
        const Ogre::Vector3 rRest = effLocal + Ogre::Vector3( 0.15f, 0.07f, 0.27f) + dummy.chestSway * 0.45f;
        Ogre::Vector3 lFlail = cLoc + Ogre::Vector3(-0.22f, 0.08f, 0.36f) + dummy.headSway * 0.7f;
        Ogre::Vector3 rFlail = cLoc + Ogre::Vector3( 0.22f, 0.08f, 0.36f) + dummy.headSway * 0.7f;
        if (dummy.hasCabinBounds)
        {
            lFlail.x = std::clamp(lFlail.x, dummy.cabMinLocal.x, dummy.cabMaxLocal.x);
            rFlail.x = std::clamp(rFlail.x, dummy.cabMinLocal.x, dummy.cabMaxLocal.x);
            lFlail.z = std::min(lFlail.z, dummy.cabMaxLocal.z);
            rFlail.z = std::min(rFlail.z, dummy.cabMaxLocal.z);
        }
        const Ogre::Vector3 lHandLoc = lRest + (lFlail - lRest) * flail;
        const Ogre::Vector3 rHandLoc = rRest + (rFlail - rRest) * flail;
        const Ogre::Vector3 lElbLoc = cLoc + Ogre::Vector3(-0.20f, -0.12f, 0.08f) + dummy.chestSway * 0.45f;
        const Ogre::Vector3 rElbLoc = cLoc + Ogre::Vector3( 0.20f, -0.12f, 0.08f) + dummy.chestSway * 0.45f;

        dummy.pos[CrashDummy::N_L_ELBOW] = ToWorld(f, lElbLoc);
        dummy.pos[CrashDummy::N_L_HAND]  = ToWorld(f, lHandLoc);
        dummy.pos[CrashDummy::N_R_ELBOW] = ToWorld(f, rElbLoc);
        dummy.pos[CrashDummy::N_R_HAND]  = ToWorld(f, rHandLoc);
    }

    dummy.headPos = dummy.pos[CrashDummy::N_HEAD];
    Ogre::Vector3 spineUp = dummy.pos[CrashDummy::N_HEAD] - dummy.pos[CrashDummy::N_NECK];
    if (spineUp.squaredLength() < 1e-5f) spineUp = f.up;
    else spineUp.normalise();

    Ogre::Vector3 hUp = (f.up * 0.65f + spineUp * 0.35f + f.right * std::sin(dummy.headRollWhip) * 0.65f).normalisedCopy();
    Ogre::Vector3 hFwd = f.fwd - hUp * f.fwd.dotProduct(hUp);
    if (hFwd.squaredLength() < 1e-5f) hFwd = f.fwd;
    else hFwd.normalise();
    hFwd = (hFwd * std::cos(dummy.headPitchWhip) + hUp * std::sin(dummy.headPitchWhip)).normalisedCopy();
    Ogre::Vector3 hRight = hFwd.crossProduct(hUp);
    if (hRight.squaredLength() < 1e-5f) hRight = f.right;
    else hRight.normalise();
    hUp = hRight.crossProduct(hFwd).normalisedCopy();

    dummy.headFwd = hFwd;
    dummy.headUp = hUp;
    dummy.prevHeadFwd = hFwd;
}

// Hard hits of the last moments, see CrashDummy::knock. false: the vehicle was put somewhere else.
bool FeelVehicle(CrashDummy& dummy, const Ogre::Vector3& carVel, float batchDt)
{
    Ogre::Vector3 rawAccel = Ogre::Vector3::ZERO;
    if (dummy.hasPrevCarVel)
    {
        const Ogre::Vector3 dv = carVel - dummy.prevCarVel;
        if (dv.length() > 110.0f) return false;
        rawAccel = dv / batchDt;
        dummy.knock = (dummy.knock + dv) * std::exp(-batchDt / 0.15f);
    }
    dummy.prevCarVel = carVel;
    dummy.hasPrevCarVel = true;
    dummy.smoothedWorldAccel += (rawAccel - dummy.smoothedWorldAccel) * (1.0f - std::exp(-batchDt * 28.0f));
    dummy.peakImpactG = std::max(dummy.peakImpactG, dummy.smoothedWorldAccel.length() / 9.81f);
    return true;
}

// How the vehicle turns, from its axes in the last batch and now.
void FeelSpin(CrashDummy& dummy, const LiveActorFrame& f, float batchDt)
{
    const Ogre::Vector3 now[3] = {f.right, f.up, f.fwd};
    if (dummy.hasPrevAxes)
    {
        Ogre::Vector3 w = Ogre::Vector3::ZERO;
        for (int i = 0; i < 3; ++i) w += dummy.prevAxes[i].crossProduct(now[i]);
        dummy.spin += (ClampVecLen(w * (0.5f / batchDt), 25.0f) - dummy.spin) * (1.0f - std::exp(-batchDt * 22.0f));
    }
    for (int i = 0; i < 3; ++i) dummy.prevAxes[i] = now[i];
    dummy.hasPrevAxes = true;
}

// Without a belt, as HitSeverity: thrown out of the seat (about a crash into a wall at 25-30 km/h), out of the car.
constexpr float UNBELTED_THROWN = 7.0f;
constexpr float UNBELTED_EJECTED = 13.0f;
constexpr float UNBELTED_WINDOW = 0.3f;        // s, a crash grows over many steps: this long the hit is still watched

// How hard the hit is, as the speed taken in a crash straight ahead, m/s. The side of a car and the spine take less than
// a belt across the chest; on a motorcycle the legs take the landing.
float HitSeverity(const CrashDummy& dummy, const LiveActorFrame& f, SeatHold hold)
{
    const Ogre::Vector3 hit = ToLocalDir(f, dummy.knock);
    return Ogre::Vector3(hit.x * 1.35f, hit.y * (hold == SeatHold::HANDLEBAR ? 0.6f : 1.15f), hit.z).length();
}

// Gear takes a light hit almost whole; its padding is used up in a heavy one.
inline float GearLeaves(float guard, float amount)
{
    return 1.0f - guard * (1.0f - 0.4f * std::clamp(amount, 0.0f, 1.0f));
}

inline void AddZoneInjury(CrashDummy& dummy, int zone, float amount, float guard)
{
    if (zone < 0 || zone >= CrashDummy::NUM_INJURY_ZONES) return;
    auto add = [zone](std::array<float, CrashDummy::NUM_INJURY_ZONES>& injury, float hit) {
        if (hit <= 0.002f) return;
        float& cur = injury[static_cast<size_t>(zone)];
        cur = std::min(1.0f, std::max(cur, hit) + std::min(cur, hit) * 0.22f);
    };
    add(dummy.bareInjury, amount);
    add(dummy.injury, amount * GearLeaves(guard, amount));
}

// What the gear does for a whole arm or leg when it is not known which part of it was hit.
inline float ZoneBlowGuard(const CrashDummy& dummy, int zone)
{
    const auto& b = dummy.gear.blow;
    switch (zone)
    {
        case CrashDummy::IZ_HEAD:   return b[CrashDummy::N_HEAD];
        case CrashDummy::IZ_NECK:   return b[CrashDummy::N_NECK];
        case CrashDummy::IZ_CHEST:  return b[CrashDummy::N_CHEST];
        case CrashDummy::IZ_PELVIS: return b[CrashDummy::N_PELVIS];
        case CrashDummy::IZ_ARM_L:  return 0.5f * (b[CrashDummy::N_L_ELBOW] + b[CrashDummy::N_L_HAND]);
        case CrashDummy::IZ_ARM_R:  return 0.5f * (b[CrashDummy::N_R_ELBOW] + b[CrashDummy::N_R_HAND]);
        case CrashDummy::IZ_LEG_L:  return 0.5f * (b[CrashDummy::N_L_KNEE] + b[CrashDummy::N_L_FOOT]);
        case CrashDummy::IZ_LEG_R:  return 0.5f * (b[CrashDummy::N_R_KNEE] + b[CrashDummy::N_R_FOOT]);
        default: return 0.0f;
    }
}

inline int InjuryZoneForNode(int nodeIdx)
{
    switch (nodeIdx)
    {
        case CrashDummy::N_HEAD:    return CrashDummy::IZ_HEAD;
        case CrashDummy::N_NECK:    return CrashDummy::IZ_NECK;
        case CrashDummy::N_CHEST:   return CrashDummy::IZ_CHEST;
        case CrashDummy::N_PELVIS:  return CrashDummy::IZ_PELVIS;
        case CrashDummy::N_L_ELBOW:
        case CrashDummy::N_L_HAND:  return CrashDummy::IZ_ARM_L;
        case CrashDummy::N_R_ELBOW:
        case CrashDummy::N_R_HAND:  return CrashDummy::IZ_ARM_R;
        case CrashDummy::N_L_KNEE:
        case CrashDummy::N_L_FOOT:  return CrashDummy::IZ_LEG_L;
        case CrashDummy::N_R_KNEE:
        case CrashDummy::N_R_FOOT:  return CrashDummy::IZ_LEG_R;
        default: return CrashDummy::IZ_CHEST;
    }
}

// Out of the car, up and ahead, as fast as the hit was hard. From here on PATH C of StepCrashDummy.
void FlyOut(CrashDummy& dummy, const Actor& hostActor, const LiveActorFrame& f, const Ogre::Vector3& carVel, float severity)
{
    const bool exploded = hostActor.ar_exploded;
    dummy.ragdollInCabin = false;
    dummy.ejected = true;
    dummy.ejectExitTimer = 0.24f;
    dummy.injuryCauses |= CrashDummy::CAUSE_EJECTED;
    const float ejFrac = std::clamp((severity - 8.0f) / 14.0f, 0.18f, 1.0f);
    const float headFactor = dummy.airbagCushioned ? 0.55f : 1.0f;
    AddZoneInjury(dummy, CrashDummy::IZ_HEAD,   ejFrac * 0.62f * headFactor, ZoneBlowGuard(dummy, CrashDummy::IZ_HEAD));
    AddZoneInjury(dummy, CrashDummy::IZ_NECK,   ejFrac * 0.48f, ZoneBlowGuard(dummy, CrashDummy::IZ_NECK));
    AddZoneInjury(dummy, CrashDummy::IZ_CHEST,  ejFrac * 0.52f, ZoneBlowGuard(dummy, CrashDummy::IZ_CHEST));
    AddZoneInjury(dummy, CrashDummy::IZ_PELVIS, ejFrac * 0.30f, ZoneBlowGuard(dummy, CrashDummy::IZ_PELVIS));
    AddZoneInjury(dummy, CrashDummy::IZ_LEG_L,  ejFrac * 0.36f, ZoneBlowGuard(dummy, CrashDummy::IZ_LEG_L));
    AddZoneInjury(dummy, CrashDummy::IZ_LEG_R,  ejFrac * 0.36f, ZoneBlowGuard(dummy, CrashDummy::IZ_LEG_R));
    dummy.headPeakG = std::max(dummy.headPeakG, severity * 4.4f * headFactor * GearLeaves(dummy.gear.blow[CrashDummy::N_HEAD], ejFrac));
    dummy.chestPeakG = std::max(dummy.chestPeakG, severity * 3.6f * GearLeaves(dummy.gear.blow[CrashDummy::N_CHEST], ejFrac));
    const float kickMag = std::clamp(severity * 0.75f, 4.5f, 16.5f);
    const Ogre::Vector3 ahead = ComputeLiveActorFrame(hostActor).fwd; // not where the seat faces
    Ogre::Vector3 ejectDir = exploded ? (f.up * 0.85f + ahead * 0.45f) : (ahead * 0.82f + f.up * 0.57f);
    ejectDir.normalise();
    Ogre::Vector3 launchVel = carVel + ejectDir * kickMag;
    Ogre::Vector3 exitNudge = f.up * 0.14f + ahead * 0.16f;
    const bool openSeat = hostActor.GetBike().on || hostActor.IsOpenCockpit();
    if (openSeat && !exploded)
    {
        // Keep the rider's momentum through a frontal or sideways stop. A slow tip-over
        // should let the rider fall, without the minimum windscreen launch speed.
        const Ogre::Vector3 lost = -ClampVecLen(dummy.knock, 45.0f);
        const float lift = std::clamp(lost.dotProduct(ahead) * 0.24f, 0.0f, 3.0f);
        launchVel = carVel + lost + f.up * lift;
        exitNudge = f.up * 0.04f;
    }
    dummy.verletDt = 1.0f / 120.0f;
    // Impart realistic ejection tumble (upper body pitches forward over the dash/windshield
    // while legs trail slightly, plus slight natural asymmetry & vehicle spin) instead of
    // launching all 12 nodes with identical linear velocity in a frozen seated pose.
    const Ogre::Vector3 com = (dummy.pos[CrashDummy::N_PELVIS] + dummy.pos[CrashDummy::N_CHEST]) * 0.5f;
    const float sideSign = (dummy.id & 1) ? 1.0f : -1.0f;
    const float pitchRate = openSeat
        ? std::clamp(severity * 0.20f, 1.2f, 4.2f)
        : std::clamp(severity * 0.28f, 2.2f, 5.2f);
    const float yawRate  = sideSign * std::clamp(severity * 0.08f, 0.5f, 1.8f);
    const float rollRate = -sideSign * std::clamp(severity * 0.06f, 0.4f, 1.4f);
    const Ogre::Vector3 omega = f.right * pitchRate + f.up * yawRate + ahead * rollRate
                              + ClampVecLen(dummy.spin * 0.45f, 4.0f);
    for (int i = 0; i < CrashDummy::NUM_NODES; ++i)
    {
        Ogre::Vector3 nodeVel = launchVel + omega.crossProduct(dummy.pos[i] - com);
        if (!openSeat)
        {
            // Shins/knees brush the dash/wheel on exit; arms naturally open out of the sitting posture.
            if (i == CrashDummy::N_L_FOOT || i == CrashDummy::N_R_FOOT)
                nodeVel -= ahead * 1.4f + f.up * 0.6f;
            else if (i == CrashDummy::N_L_HAND || i == CrashDummy::N_L_ELBOW)
                nodeVel -= f.right * 0.9f - f.up * 0.6f;
            else if (i == CrashDummy::N_R_HAND || i == CrashDummy::N_R_ELBOW)
                nodeVel += f.right * 0.9f + f.up * 0.6f;
        }
        dummy.pos[i] += exitNudge;
        dummy.prevPos[i] = dummy.pos[i] - nodeVel * (1.0f / 120.0f);
    }
}

// How much of the muscles is left, and which hand is torn off the wheel. Muscles are back a second or two after the hit,
// but not while the car tumbles or lies on its side or roof.
void LoseHold(CrashDummy& dummy, const LiveActorFrame& f, float batchDt, float severity, SeatHold hold, const Ogre::Vector3& carVel)
{
    const float hit = Smooth((severity - 3.0f) / 6.0f);
    float tumble = 0.0f;
    if (hold == SeatHold::BELT)
    {
        // Turning flat, as in a slide, throws nobody about; rolling over does.
        const float roll = (dummy.spin - f.up * dummy.spin.dotProduct(f.up)).length();
        tumble = std::max(0.80f * Smooth((0.72f - f.up.y) / 0.55f), 0.85f * Smooth((roll - 1.4f) / 2.4f));
    }
    const float want = std::max(hit, tumble);
    dummy.shock = std::max(want, dummy.shock - batchDt / 1.7f);

    // The arms feel a push along the car, not a landing: that goes into the seat.
    const Ogre::Vector3 push = ToLocalDir(f, dummy.knock);
    const float pull = Smooth((Ogre::Vector3(push.x, push.y * 0.45f, push.z).length() - 2.2f) / 6.0f);
    for (int side = 0; side < 2; ++side)
    {
        // One hand holds on longer than the other, and it is the first one back.
        const bool strong = side == (dummy.id & 1);
        if (hold == SeatHold::BELT && std::max(pull, tumble) > (strong ? 0.50f : 0.28f))
        {
            if (!dummy.handTorn[side] && dummy.handOff[side] <= 0.0f)
            {
                // The arm goes on at the speed the car had before the hit.
                const Ogre::Vector3 thrown = carVel - ClampVecLen(dummy.knock, 9.0f) * 0.55f;
                for (int i : {side == 0 ? CrashDummy::N_L_ELBOW : CrashDummy::N_R_ELBOW, side == 0 ? CrashDummy::N_L_HAND : CrashDummy::N_R_HAND})
                    dummy.prevPos[i] = dummy.pos[i] - thrown * dummy.verletDt;
            }
            dummy.handTorn[side] = true;
            dummy.handWait[side] = strong ? 0.10f : 0.45f;
        }
        else if (dummy.handTorn[side] && dummy.shock < 0.22f && (dummy.handWait[side] -= batchDt) <= 0.0f)
            dummy.handTorn[side] = false;
        dummy.handOff[side] = dummy.handTorn[side] ? std::min(1.0f, dummy.handOff[side] + batchDt / 0.09f)
                                                   : std::max(0.0f, dummy.handOff[side] - batchDt / 0.50f);
    }
}

// Contact with the occupant-facing half of the inflating fabric, in seat coordinates.
// Pressure pushes the head and chest back and dissipates the closing speed.
struct Cushion
{
    const FrontalAirbag* module = nullptr;
    float pressure = 0.f;
    Ogre::Vector3 origin, normal, up;

    Cushion(const Actor& actor, const CrashDummy& dummy)
    {
        pressure = actor.ar_airbags.Pressure();
        if (pressure <= 0.f || !dummy.anchorHip) return;
        const auto& modules = actor.ar_occupants.airbags.modules;
        for (size_t i = 0; i < modules.size(); ++i)
        {
            if (!(actor.ar_airbags.mask & (1 << i)) || modules[i].seat != dummy.seatLabel) continue;
            module = &modules[i];
            origin = ToLocal(ComputeCanonicalInitFrame(actor), module->mount);
            const float a = module->tilt * 0.017453293f;
            normal = Ogre::Vector3(0.f, std::sin(a), -std::cos(a));
            up = Ogre::Vector3(0.f, std::cos(a), std::sin(a));
            break;
        }
    }

    float Depth(const Ogre::Vector3& point, float radius) const
    {
        const auto rel = point - origin;
        const auto& size = module->size;
        const float u = rel.x / (size.x * 0.5f + radius);
        const float v = rel.dotProduct(up) / (size.y * 0.5f + radius);
        const float r2 = u*u + v*v;
        if (r2 >= 1.f || rel.dotProduct(normal) < -radius) return 0.f;
        const float surface = size.z * (0.50f + 0.50f * std::sqrt(1.f - r2));
        return std::max(0.f, pressure * surface + radius - rel.dotProduct(normal));
    }
};

// The body in the seat, in the coordinates of the car: hips held by the belt, the chest bends forward into it, the head
// whips after the chest. What pushes is what a person in the car feels: its acceleration, its turning, and gravity once the
// car no longer stands upright. Muscles hold against it; how much is left of them says `shock`. A senseless one has none:
// it hangs in the belt.
void SwayInSeat(CrashDummy& dummy, const Actor& actor, const LiveActorFrame& f, float batchDt, float severity, bool senseless, bool belted = true)
{
    const Cushion cushion(actor, dummy);
    const Ogre::Vector3 localAccel = ToLocalDir(f, dummy.smoothedWorldAccel);
    const Ogre::Vector3 seat = dummy.baseSeatLocal + dummy.manualOffset + Ogre::Vector3(0.0f, 0.35f, 0.0f);
    const Ogre::Vector3 spin = ToLocalDir(f, dummy.spin);
    const Ogre::Vector3 outward = ClampVecLen(spin.crossProduct(seat.crossProduct(spin)), 60.0f);
    const float accelG = localAccel.length() / 9.81f;
    const int subN = std::clamp(static_cast<int>(std::ceil(batchDt * 120.0f - 0.01f)), 1, 6);
    const float sdt = batchDt / static_cast<float>(subN);

    // On the side or upside down he hangs in the belt.
    const Ogre::Vector3 hang = ToLocalDir(f, Ogre::Vector3(0.0f, -1.0f, 0.0f)) + Ogre::Vector3(0.0f, 1.0f, 0.0f);

    dummy.daze = std::max(dummy.daze - batchDt / 4.5f, Smooth((severity - 6.0f) / 9.0f));
    const float droop = Smooth(dummy.daze / 0.45f);
    const float shake = 0.13f * std::sin(dummy.daze * 24.0f) * droop * Smooth((0.6f - dummy.daze) / 0.2f);

    Ogre::Vector3 push = outward - localAccel;
    Ogre::Vector3 pelvisTo, chestTo, headTo;
    const float shock = senseless ? 1.0f : dummy.shock;
    const float tone = 1.0f - 0.60f * shock;
    float kC, dC, gC, kH, dH, gH, whip, side = 0.0f, upright = 1.0f;
    if (senseless)
    {
        // Falls over forwards and a little to the side the last hit pushed him to; upside down the head hangs down.
        const Ogre::Vector3 thrown = accelG > 3.0f ? push * (0.62f * (1.0f - 3.0f / accelG)) : Ogre::Vector3::ZERO;
        side = (dummy.id & 1) ? 1.0f : -1.0f;
        upright = std::clamp(1.0f - hang.y, -1.0f, 1.0f);
        pelvisTo = Ogre::Vector3(hang.x * 0.015f, hang.y * 0.018f, hang.z * 0.012f + 0.030f * std::max(0.0f, upright));
        chestTo = Ogre::Vector3(hang.x * 0.110f + side * 0.045f, 0.0f, std::max(0.0f, upright) * 0.125f + hang.z * 0.090f);
        headTo = Ogre::Vector3(hang.x * 0.120f + side * 0.055f, 0.0f, std::max(0.0f, upright) * 0.215f + hang.z * 0.100f);
        kC = 60.0f, dC = 9.0f, gC = 0.22f, kH = 60.0f, dH = 6.5f, gH = 0.30f, whip = 0.45f;
        push += thrown * 2.6f;
    }
    else
    {
        push += hang * 9.81f;
        // A hard landing folds the back: down and forward.
        push.z += 0.40f * shock * std::max(0.0f, -push.y - 15.0f);
        pelvisTo = Ogre::Vector3::ZERO;
        chestTo = Ogre::Vector3(0.0f, 0.0f, droop * 0.055f);
        headTo = Ogre::Vector3(0.0f, 0.0f, droop * 0.095f);
        // Keep realistic human posture damping so driving bumps never trigger liquid bobblehead sway.
        kC = 175.0f * tone, dC = 2.0f * std::sqrt(kC) * (0.92f - 0.34f * shock), gC = 0.38f + 0.22f * shock;
        kH = 135.0f * tone, dH = 2.0f * std::sqrt(kH) * (0.85f - 0.32f * shock), gH = 0.36f + 0.12f * shock;
        whip = 0.48f * shock;
    }

    // Stops at the end of what belt, seat and door leave
    auto stop = [](float& x, float& v, float lo, float hi)
    {
        if (x < lo) { x = lo; if (v < 0.0f) v *= -0.25f; }
        if (x > hi) { x = hi; if (v > 0.0f) v *= -0.25f; }
    };
    const float lean = 0.150f + 0.030f * shock;

    for (int s = 0; s < subN; ++s)
    {
        const float kP = 420.0f, dP = 42.0f - 18.0f * shock;
        dummy.pelvisSwayVel += (push * (0.10f + 0.10f * shock) + (pelvisTo - dummy.pelvisSway) * kP - dummy.pelvisSwayVel * dP) * sdt;
        dummy.pelvisSway += dummy.pelvisSwayVel * sdt;
        stop(dummy.pelvisSway.x, dummy.pelvisSwayVel.x, -0.035f, 0.035f);
        stop(dummy.pelvisSway.y, dummy.pelvisSwayVel.y, -0.022f, 0.050f);
        // Without a belt the hips slide further on the cushion, while leg/arm bracing limits flopping.
        stop(dummy.pelvisSway.z, dummy.pelvisSwayVel.z, -0.012f, belted ? 0.045f : 0.068f);

        const Ogre::Vector3 chestWas = dummy.chestSwayVel;
        Ogre::Vector3 belt = Ogre::Vector3::ZERO;       // slack first, then it catches
        if (belted && dummy.chestSway.z > 0.10f) belt.z = -(dummy.chestSway.z - 0.10f) * 700.0f;
        dummy.chestSwayVel += (push * gC + belt + (chestTo - dummy.chestSway) * kC - dummy.chestSwayVel * dC) * sdt;
        dummy.chestSway += dummy.chestSwayVel * sdt;
        stop(dummy.chestSway.x, dummy.chestSwayVel.x, -lean, lean);
        stop(dummy.chestSway.y, dummy.chestSwayVel.y, -0.055f, 0.055f);
        stop(dummy.chestSway.z, dummy.chestSwayVel.z, -0.045f, belted ? 0.200f : 0.240f);

        // The neck is bent by what pushes the head and by the chest that stops below it.
        const Ogre::Vector3 jerk = ClampVecLen(dummy.chestSwayVel - chestWas, 3.0f) * whip;
        dummy.headSwayVel += (push * gH + (headTo - dummy.headSway) * kH - dummy.headSwayVel * dH) * sdt - jerk;
        dummy.headSway += dummy.headSwayVel * sdt;
        stop(dummy.headSway.x, dummy.headSwayVel.x, -0.210f, 0.210f);
        stop(dummy.headSway.y, dummy.headSwayVel.y, -0.085f, 0.085f);
        stop(dummy.headSway.z, dummy.headSwayVel.z, -0.110f, 0.260f);

        if (cushion.module)
        {
            Ogre::Vector3 p, c, n, h;
            SeatedSpine(dummy, p, c, n, h);
            auto absorb = [&](float penetration, float& offset, float& speed, float limit) -> bool
            {
                if (penetration <= 0.f) return false;
                const float weight = 1.f - std::exp(-sdt * 155.f * cushion.pressure);
                offset = std::max(limit, offset - penetration * weight);
                if (speed > 0.f) speed *= 1.f - weight;
                return true;
            };
            const bool cHit = absorb(cushion.Depth(c, 0.145f), dummy.chestSway.z, dummy.chestSwayVel.z, -0.045f);
            const bool hHit = absorb(cushion.Depth(h, 0.165f), dummy.headSway.z, dummy.headSwayVel.z, -0.11f);
            if (cHit || hHit)
            {
                dummy.airbagCushioned = true;
                dummy.injuryCauses |= CrashDummy::CAUSE_AIRBAG;
            }
        }

        // The face stops at the steering wheel.
        if (dummy.hasSteeringWheel)
        {
            Ogre::Vector3 pLoc, cLoc, nLoc, hLoc;
            SeatedSpine(dummy, pLoc, cLoc, nLoc, hLoc);
            Ogre::Vector3 away = hLoc - (dummy.steerLocal + dummy.manualOffset);
            const float d = away.normalise();
            constexpr float FACE = 0.25f;
            if (d > 1e-4f && d < FACE)
            {
                dummy.headSway += away * (FACE - d);
                const float into = dummy.headSwayVel.dotProduct(away);
                if (into < 0.0f)
                {
                    const float strikeSpeed = -into;
                    if (strikeSpeed > 1.8f && !dummy.airbagCushioned)
                    {
                        const float hitSev = std::clamp((strikeSpeed - 1.8f) / 6.5f, 0.0f, 1.0f);
                        AddZoneInjury(dummy, CrashDummy::IZ_HEAD, hitSev * 0.85f, dummy.gear.blow[CrashDummy::N_HEAD]);
                        AddZoneInjury(dummy, CrashDummy::IZ_NECK, hitSev * 0.48f, dummy.gear.blow[CrashDummy::N_NECK]);
                        dummy.headPeakG = std::max(dummy.headPeakG, strikeSpeed * 12.5f * GearLeaves(dummy.gear.blow[CrashDummy::N_HEAD], hitSev));
                        dummy.injuryCauses |= CrashDummy::CAUSE_WHEEL;
                    }
                    dummy.headSwayVel -= away * (into * 1.3f);
                }
            }
        }

        // The head turns with the neck.
        float pitchTo, rollTo, kT = 78.0f, dT = 11.5f;
        if (senseless)
        {
            pitchTo = -0.85f * std::max(0.0f, upright) + 0.25f * std::max(0.0f, -upright);
            rollTo = side * 0.30f + std::clamp(hang.x * 0.5f, -0.4f, 0.4f);
        }
        else
        {
            pitchTo = std::clamp(-2.3f * dummy.headSway.z - 1.1f * dummy.chestSway.z, -0.85f, 0.35f) - 0.35f * droop;
            rollTo = std::clamp(1.9f * dummy.headSway.x + 0.9f * dummy.chestSway.x, -0.55f, 0.55f) + shake;
            kT = 78.0f + 160.0f * shock, dT = 11.5f + 4.0f * shock;
        }
        dummy.headPitchVel += ((pitchTo - dummy.headPitchWhip) * kT - dummy.headPitchVel * dT) * sdt;
        dummy.headRollVel  += ((rollTo - dummy.headRollWhip) * kT - dummy.headRollVel * dT) * sdt;
        dummy.headPitchWhip = std::clamp(dummy.headPitchWhip + dummy.headPitchVel * sdt, -1.0f, 0.42f);
        dummy.headRollWhip  = std::clamp(dummy.headRollWhip + dummy.headRollVel * sdt, -0.65f, 0.65f);

        // Feet stay on the floor until the car throws them off it.
        const float kF = 260.0f - 190.0f * shock;
        dummy.feetSwayVel += (push * (0.75f * shock) - dummy.feetSway * kF - dummy.feetSwayVel * (1.3f * std::sqrt(kF))) * sdt;
        dummy.feetSway += dummy.feetSwayVel * sdt;
        stop(dummy.feetSway.x, dummy.feetSwayVel.x, -0.120f, 0.120f);
        stop(dummy.feetSway.y, dummy.feetSwayVel.y, 0.0f, 0.220f);
        stop(dummy.feetSway.z, dummy.feetSwayVel.z, -0.100f, 0.060f);

        dummy.armFlailBlend = std::max(0.0f, dummy.armFlailBlend - sdt * 3.0f);
    }

    // Real biomechanical seated impact load (Euro NCAP style: ignores normal driving bumps < 11G).
    if (accelG > 11.0f || severity > 5.5f)
    {
        const float load = std::max(std::clamp((accelG - 11.0f) / 48.0f, 0.0f, 1.0f),
                                    std::clamp((severity - 5.5f) / 16.0f, 0.0f, 1.0f));
        if (load > 0.02f)
        {
            const float bagMul = dummy.airbagCushioned ? 0.42f : 1.0f;
            const float latSign = (localAccel.x >= 0.0f) ? 1.0f : -1.0f;
            const float latBias = std::clamp(std::fabs(localAccel.x) / std::max(1.0f, localAccel.length()), 0.0f, 1.0f);
            const auto jolt = [&dummy](int zone) { return dummy.gear.jolt[static_cast<size_t>(zone)]; };
            // Without a belt it is the dashboard that stops him, more than half of it is a blow.
            const auto thrown = [&](int zone) { return 0.6f * ZoneBlowGuard(dummy, zone) + 0.4f * jolt(zone); };
            if (belted)
            {
                dummy.injuryCauses |= CrashDummy::CAUSE_BELT;
                AddZoneInjury(dummy, CrashDummy::IZ_CHEST,  load * 0.56f * (dummy.airbagCushioned ? 0.72f : 1.0f), jolt(CrashDummy::IZ_CHEST));
                AddZoneInjury(dummy, CrashDummy::IZ_NECK,   load * 0.54f * (0.55f + 0.45f * bagMul), jolt(CrashDummy::IZ_NECK));
                AddZoneInjury(dummy, CrashDummy::IZ_HEAD,   load * 0.46f * bagMul, jolt(CrashDummy::IZ_HEAD));
                AddZoneInjury(dummy, CrashDummy::IZ_PELVIS, load * 0.34f, jolt(CrashDummy::IZ_PELVIS));
                AddZoneInjury(dummy, CrashDummy::IZ_ARM_L,  load * (0.20f + (latSign < 0.0f ? 0.28f * latBias : 0.0f)), jolt(CrashDummy::IZ_ARM_L));
                AddZoneInjury(dummy, CrashDummy::IZ_ARM_R,  load * (0.20f + (latSign > 0.0f ? 0.28f * latBias : 0.0f)), jolt(CrashDummy::IZ_ARM_R));
                AddZoneInjury(dummy, CrashDummy::IZ_LEG_L,  load * 0.26f, jolt(CrashDummy::IZ_LEG_L));
                AddZoneInjury(dummy, CrashDummy::IZ_LEG_R,  load * 0.26f, jolt(CrashDummy::IZ_LEG_R));
                dummy.chestPeakG = std::max(dummy.chestPeakG, accelG * (dummy.airbagCushioned ? 0.68f : 0.85f));
                dummy.headPeakG  = std::max(dummy.headPeakG,  accelG * (dummy.airbagCushioned ? 0.52f : 0.95f));
            }
            else
            {
                AddZoneInjury(dummy, CrashDummy::IZ_HEAD,   load * 0.84f * bagMul, thrown(CrashDummy::IZ_HEAD));
                AddZoneInjury(dummy, CrashDummy::IZ_NECK,   load * 0.68f, thrown(CrashDummy::IZ_NECK));
                AddZoneInjury(dummy, CrashDummy::IZ_CHEST,  load * 0.78f * (dummy.airbagCushioned ? 0.65f : 1.0f), thrown(CrashDummy::IZ_CHEST));
                AddZoneInjury(dummy, CrashDummy::IZ_PELVIS, load * 0.44f, thrown(CrashDummy::IZ_PELVIS));
                AddZoneInjury(dummy, CrashDummy::IZ_LEG_L,  load * 0.56f, thrown(CrashDummy::IZ_LEG_L));
                AddZoneInjury(dummy, CrashDummy::IZ_LEG_R,  load * 0.56f, thrown(CrashDummy::IZ_LEG_R));
                AddZoneInjury(dummy, CrashDummy::IZ_ARM_L,  load * 0.42f, thrown(CrashDummy::IZ_ARM_L));
                AddZoneInjury(dummy, CrashDummy::IZ_ARM_R,  load * 0.42f, thrown(CrashDummy::IZ_ARM_R));
                dummy.chestPeakG = std::max(dummy.chestPeakG, accelG * 1.08f);
                dummy.headPeakG  = std::max(dummy.headPeakG,  accelG * (dummy.airbagCushioned ? 0.65f : 1.32f));
            }
        }
    }
}

// Arms that hold nothing hang from the shoulders and swing: onto the lap, beside the seat, towards the roof of an
// overturned car.
void DropArms(CrashDummy& dummy, const Actor& actor, const LiveActorFrame& f, const Ogre::Vector3& carVel, float gravity, float batchDt, bool left, bool right)
{
    const float k = dummy.bodyScale / DUMMY_BODY_SCALE;
    const int steps = std::clamp(static_cast<int>(std::round(batchDt * 120.0f)), 1, 6);
    const float dt = batchDt / static_cast<float>(steps);
    const float previousDt = dummy.verletDt;
    dummy.verletDt = dt;
    const Ogre::Vector3 hip = ToLocal(f, dummy.pos[CrashDummy::N_PELVIS]);
    const Ogre::Vector3 chest = dummy.pos[CrashDummy::N_CHEST];
    constexpr int ARM[4] = {CrashDummy::N_L_ELBOW, CrashDummy::N_L_HAND, CrashDummy::N_R_ELBOW, CrashDummy::N_R_HAND};
    const bool on[2] = {left, right};
    const Cushion cushion(actor, dummy);
    // When the bag vents, the wrists lose their support even if the car is still
    // rolling. Let a second blow or a rollover throw the arms freely again.
    const float venting = actor.ar_airbags.mask ? Smooth((actor.ar_airbags.age - 0.19f) / 0.48f) : 0.f;
    const float quiet = 1.f - Smooth((dummy.smoothedWorldAccel.length() - 6.f) / 16.f);
    const float settling = std::max(Smooth((dummy.stillTime - 0.15f) / 0.65f), venting * quiet)
                         * Smooth((f.up.y - 0.5f) * 2.0f);
    for (int s = 0; s < steps; ++s)
    {
        for (int a = 0; a < 4; ++a)
        {
            const int i = ARM[a];
            if (!on[a / 2]) continue;
            // Air and joints slow them down against the cabin, not against the world
            const Ogre::Vector3 cabVel = carVel + dummy.spin.crossProduct(dummy.pos[i] - f.origin);
            const Ogre::Vector3 rel = ((dummy.pos[i] - dummy.prevPos[i]) / (s == 0 ? previousDt : dt) - cabVel) * std::exp(-dt * (2.8f + 12.0f * settling));
            dummy.prevPos[i] = dummy.pos[i];
            dummy.pos[i] += (cabVel + ClampVecLen(rel, 12.0f)) * dt + Ogre::Vector3(0.0f, gravity * dt * dt, 0.0f);
        }
        for (int side = 0; side < 2; ++side)
        {
            if (!on[side]) continue;
            Ogre::Vector3& elbow = dummy.pos[ARM[side * 2]];
            Ogre::Vector3& hand = dummy.pos[ARM[side * 2 + 1]];
            const float out = side == 0 ? -1.0f : 1.0f;
            Ogre::Vector3 shoulder = chest + ToWorldDir(f, Ogre::Vector3(out * 0.15f, 0.06f, 0.0f)) * k;
            if (settling > 0.0f)
            {
                // In an upright, stopped car the forearm comes to rest on the thigh.
                const auto lap = hip + Ogre::Vector3(out * 0.13f, 0.115f, 0.22f) * k;
                const auto sideRest = hip + Ogre::Vector3(out * 0.20f, 0.10f, -0.01f) * k;
                const float weight = settling * 115.0f * dt * dt;
                hand += (ToWorld(f, lap) - hand) * weight;
                elbow += (ToWorld(f, sideRest) - elbow) * weight;
            }
            for (int iter = 0; iter < 6; ++iter)
            {
                SolveDistanceConstraint(shoulder, 0.0f, elbow, 1.0f, 0.245f * k);
                SolveDistanceConstraint(elbow, 0.4f, hand, 1.0f, 0.24f * k);
                // Keep some bend in a hanging arm and keep the wrist out of the shoulder.
                SolveMinDistance(shoulder, 0.0f, hand, 1.0f, 0.14f * k, 1.0f);
                SolveMaxDistance(shoulder, 0.0f, hand, 1.0f, 0.475f * k, 1.0f);
                for (Ogre::Vector3* p : {&elbow, &hand})
                {
                    // Contact corrections change position, not momentum. In particular,
                    // moving a wrist up onto the thigh must not launch it on the next step.
                    const int index = ARM[side * 2 + (p == &hand ? 1 : 0)];
                    Ogre::Vector3 l = ToLocal(f, *p) - hip;
                    const Ogre::Vector3 before = l;
                    if (p == &elbow)
                    {
                        l.x = out * std::max(l.x * out, 0.155f * k);
                        l.z = std::max(l.z, -0.075f * k);
                    }
                    else
                    {
                        if (std::abs(l.x) < 0.23f * k)
                        {
                            l.z = std::max(l.z, 0.135f * k);
                            l.y = std::max(l.y, 0.115f * k);
                        }
                        l.z = std::max(l.z, 0.02f * k);
                    }
                    if (cushion.module)
                    {
                        // The steering bag separates the wrists and the elbows. Do not feed
                        // the whole displacement of the unfolding cloth back as velocity.
                        const auto rel = hip + l - cushion.origin;
                        const float reach = rel.dotProduct(cushion.normal);
                        const auto& size = cushion.module->size;
                        if (cushion.module->driver && reach > -0.10f && reach < size.z + 0.10f)
                        {
                            const float t = rel.dotProduct(cushion.up) / (size.y * 0.5f + 0.09f);
                            const float width = size.x * 0.5f * std::sqrt(std::max(0.f, 1.f - t*t));
                            const float clearance = (width + (p == &elbow ? 0.064f : 0.045f)) * std::sqrt(cushion.pressure);
                            const float move = std::max(0.f, clearance - out * rel.x);
                            l.x += move * out;
                        }
                        else if (!cushion.module->driver)
                        {
                            const float amount = cushion.Depth(hip + l, 0.05f);
                            l.z -= std::min(amount * 0.4f, 0.025f);
                        }
                    }
                    // The windscreen leans over the dashboard
                    l.z = std::min(l.z, 0.62f * k - 1.1f * std::max(0.0f, l.y - 0.30f * k));
                    dummy.prevPos[index] += ToWorldDir(f, l - before);
                    *p = ToWorld(f, l + hip);
                }
            }
        }
        for (int a = 0; a < 4; ++a)
            if (on[a / 2])
                ConfineNodeInsideCabin(dummy.pos[ARM[a]], dummy.prevPos[ARM[a]], 0.05f, f, carVel, dummy.cabMinLocal, dummy.cabMaxLocal, dt, 0.5f);
    }
}

// Tiny position errors in the cabin constraints otherwise keep driving loose joints
// long after a crash. Sleep relative to the cabin, so settling suspension still carries
// the whole body. Wake on motion, a new impact, a change of belt or an open door.
bool RestInCabin(CrashDummy& dummy, const LiveActorFrame& f, const Ogre::Vector3& carVel,
                 float dt, bool released)
{
    constexpr float SETTLE = 1.5f;
    if (released || dummy.throwTimer > 0.0f || carVel.length() > 0.18f || dummy.spin.length() > 0.15f)
    {
        dummy.stillTime = 0.0f;
        return false;
    }
    if (dummy.stillTime < SETTLE)
    {
        dummy.stillTime += dt;
        if (dummy.stillTime < SETTLE) return false;
        for (int i = 0; i < CrashDummy::NUM_NODES; ++i)
            dummy.restingLocal[i] = ToLocal(f, dummy.pos[i]);
        dummy.restingHeadFwd = ToLocalDir(f, dummy.headFwd);
        dummy.restingHeadUp = ToLocalDir(f, dummy.headUp);
    }
    for (int i = 0; i < CrashDummy::NUM_NODES; ++i)
        dummy.pos[i] = dummy.prevPos[i] = ToWorld(f, dummy.restingLocal[i]);
    dummy.headPos = dummy.pos[CrashDummy::N_HEAD];
    dummy.headFwd = dummy.prevHeadFwd = ToWorldDir(f, dummy.restingHeadFwd);
    dummy.headUp = ToWorldDir(f, dummy.restingHeadUp);
    return true;
}

// The seated pose for this moment; free arms go their own way.
void PoseInSeat(CrashDummy& dummy, const Actor& actor, const LiveActorFrame& f, const Ogre::Vector3& carVel, float gravity, float batchDt)
{
    const std::array<Ogre::Vector3, CrashDummy::NUM_NODES> pos = dummy.pos, prev = dummy.prevPos;
    const bool off[2] = {dummy.handOff[0] > 0.0f, dummy.handOff[1] > 0.0f};
    ComposeSeatedNodes(dummy, actor, f);
    for (int i = 0; i < CrashDummy::NUM_NODES; ++i)
    {
        const bool arm = i >= CrashDummy::N_L_ELBOW && i <= CrashDummy::N_R_HAND && off[i >= CrashDummy::N_R_ELBOW];
        if (arm) dummy.pos[i] = pos[i];
        dummy.prevPos[i] = arm ? prev[i] : dummy.pos[i] - carVel * (1.0f / 120.0f);
    }
    if (off[0] || off[1]) DropArms(dummy, actor, f, carVel, gravity, batchDt, off[0], off[1]);
    else dummy.verletDt = 1.0f / 120.0f;
}

} // namespace

std::vector<std::pair<int, std::vector<int>>> FindCommandProps(const Actor& actor)
{
    std::vector<std::pair<int, std::vector<int>>> out;
    int slot = 0;      // same order as in FindSteeringWheels
    for (size_t pi = 0; pi < actor.ar_prop_defs.size(); ++pi)
    {
        const PropDef& pd = actor.ar_prop_defs[pi];
        const auto loaded = [&](const std::string& mesh) { return actor.ar_loaded_submeshes.count(mesh) != 0; };
        if (pd.isSteeringWheel && !pd.meshName.empty() && pd.meshName != pd.steerMeshName && loaded(pd.meshName)) ++slot;
        if (!loaded(pd.isSteeringWheel ? pd.steerMeshName : pd.meshName)) continue;
        const int mySlot = slot++;
        std::vector<int> keys;
        if (pi < actor.ar_prop_anims.size())
            for (const auto& an : actor.ar_prop_anims[pi])
                if (an.eventCmdKey > 0 && an.mode.find("rotation") != std::string::npos) keys.push_back(an.eventCmdKey);
        if (!keys.empty()) out.emplace_back(mySlot, std::move(keys));
    }
    return out;
}

bool GearLeverValue(const Actor& actor, const std::string& source, const float pose[4], float& value)
{
    if (source == "shifterman1") value = pose[0];
    else if (source == "shifterman2") value = pose[1];
    else if (source == "shifterlin")
    {
        const int gears = actor.ar_engine ? std::max(1, actor.ar_engine->getNumGears()) : 1;
        value = -(pose[2] + 2.f) / static_cast<float>(gears + 2);
    }
    else if (source == "autoshifterlin" || source == "shifterauto") value = -(std::min(pose[2], 1.f) + 2.f) / 3.f;
    else if (source == "shifterseq" || source == "sequential") value = pose[3];
    else return false;
    return true;
}

namespace {

constexpr float GEAR_NEUTRAL[4] = {-1.f, 0.5f, 0.f, 0.f};

// Rest coordinates or the coordinates of now of a prop whose gear animations stand at `pose`.
void PlaceGearLever(const Actor& actor, int prop, const float pose[4], bool rest, Ogre::Vector3& pos, Ogre::Quaternion& rot)
{
    const PropDef& pd = actor.ar_prop_defs[static_cast<size_t>(prop)];
    Ogre::Vector3 off = pd.offset, turn = pd.rotDeg;
    for (const auto& an : actor.ar_prop_anims[static_cast<size_t>(prop)])
    {
        float v = 0.f;
        if (!GearLeverValue(actor, an.source, pose, v)) continue;
        v *= an.factor;
        if (an.lowerLimit != 0.f || an.upperLimit != 0.f) v = std::clamp(v, an.lowerLimit, an.upperLimit);
        Ogre::Vector3& to = an.mode.find("offset") != std::string::npos ? off : turn;
        (an.mode[0] == 'x' ? to.x : an.mode[0] == 'y' ? to.y : to.z) += v;
    }
    const auto at = [&](int n) { return rest ? InitNodePos(actor, n) : actor.ar_nodes[n].AbsPosition; };
    const Ogre::Vector3 ref = at(pd.refNode), dx = at(pd.xNode) - ref, dy = at(pd.yNode) - ref;
    const Ogre::Vector3 normal = dy.crossProduct(dx).normalisedCopy(), refX = dx.normalisedCopy();
    pos = ref + dx * off.x + dy * off.y + normal * off.z;
    rot = Ogre::Quaternion(refX, normal, refX.crossProduct(normal)) *
        Ogre::Quaternion(Ogre::Degree(turn.z), Ogre::Vector3::UNIT_Z) *
        Ogre::Quaternion(Ogre::Degree(turn.y), Ogre::Vector3::UNIT_Y) *
        Ogre::Quaternion(Ogre::Degree(turn.x), Ogre::Vector3::UNIT_X);
}

} // namespace

GearLeverInfo FindGearLever(const Actor& actor)
{
    GearLeverInfo out;
    if (actor.ar_num_nodes <= 0 || !actor.ar_nodes || !actor.ar_engine) return out;
    for (size_t pi = 0; pi < actor.ar_prop_defs.size() && pi < actor.ar_prop_anims.size(); ++pi)
    {
        const PropDef& pd = actor.ar_prop_defs[pi];
        const auto mesh = actor.ar_loaded_submeshes.find(pd.meshName);
        if (pd.isSteeringWheel || mesh == actor.ar_loaded_submeshes.end()) continue;
        if (pd.refNode >= actor.ar_num_nodes || pd.xNode >= actor.ar_num_nodes || pd.yNode >= actor.ar_num_nodes) continue;
        bool gear = false, linear = false;
        for (const auto& an : actor.ar_prop_anims[pi])
        {
            float v;
            if (an.mode.empty() || !GearLeverValue(actor, an.source, GEAR_NEUTRAL, v)) continue;
            gear = true;
            linear = linear || an.source == "shifterlin" || an.source == "autoshifterlin" || an.source == "shifterauto";
        }
        if (!gear) continue;

        Ogre::Vector3 pos;
        Ogre::Quaternion rot;
        PlaceGearLever(actor, static_cast<int>(pi), GEAR_NEUTRAL, true, pos, rot);
        // The handle is what stands highest.
        const Ogre::Vector3 up = rot.Inverse() * ComputeCanonicalInitFrame(actor).up;
        float top = -1e9f;
        for (const auto& m : mesh->second)
            for (const auto& p : m.positions) top = std::max(top, p.dotProduct(up));
        Ogre::Vector3 lo(1e9f, 1e9f, 1e9f), hi(-1e9f, -1e9f, -1e9f);
        for (const auto& m : mesh->second)
            for (const auto& p : m.positions)
                if (p.dotProduct(up) > top - 0.04f)
                {
                    lo = Ogre::Vector3(std::min(lo.x, p.x), std::min(lo.y, p.y), std::min(lo.z, p.z));
                    hi = Ogre::Vector3(std::max(hi.x, p.x), std::max(hi.y, p.y), std::max(hi.z, p.z));
                }
        if (top < -1e8f) continue;
        out.prop = static_cast<int>(pi);
        out.automatic = linear;
        out.knob = pos + rot * ((lo + hi) * 0.5f);
        break;
    }
    return out;
}

OccupantTransform ComputeGearLeverTransform(const Actor& actor, int prop, const float pose[4])
{
    Ogre::Vector3 from, to;
    Ogre::Quaternion a, b;
    PlaceGearLever(actor, prop, GEAR_NEUTRAL, true, from, a);
    PlaceGearLever(actor, prop, pose, false, to, b);
    const Ogre::Quaternion turn = b * a.Inverse();
    return {to - turn * from, turn * Ogre::Vector3::UNIT_X, turn * Ogre::Vector3::UNIT_Y, turn * Ogre::Vector3::UNIT_Z};
}

std::vector<SteeringWheelInfo> FindSteeringWheels(const Actor& actor)
{
    std::vector<SteeringWheelInfo> out;
    if (actor.ar_num_nodes <= 0 || !actor.ar_nodes) return out;
    const LiveActorFrame canon = ComputeCanonicalInitFrame(actor);

    Ogre::Vector3 eye = canon.origin + canon.up * 0.6f;
    if (!actor.ar_cinecam_nodes.empty())
    {
        const int cam = std::clamp(actor.ar_driver_camera, 0, static_cast<int>(actor.ar_cinecam_nodes.size()) - 1);
        if (actor.ar_cinecam_nodes[cam] < actor.ar_num_nodes) eye = InitNodePos(actor, actor.ar_cinecam_nodes[cam]);
    }

    const auto euler = [](const Ogre::Vector3& deg) {
        return Ogre::Quaternion(Ogre::Degree(deg.z), Ogre::Vector3::UNIT_Z) *
               Ogre::Quaternion(Ogre::Degree(deg.y), Ogre::Vector3::UNIT_Y) *
               Ogre::Quaternion(Ogre::Degree(deg.x), Ogre::Vector3::UNIT_X);
    };
    int slot = 0;
    for (size_t pi = 0; pi < actor.ar_prop_defs.size(); ++pi)
    {
        // Same order as the prop instances of the renderer
        const PropDef& pd = actor.ar_prop_defs[pi];
        const auto loaded = [&](const std::string& mesh) { return actor.ar_loaded_submeshes.count(mesh) != 0; };
        if (pd.isSteeringWheel && !pd.meshName.empty() && pd.meshName != pd.steerMeshName && loaded(pd.meshName)) ++slot;
        const std::string& mesh = pd.isSteeringWheel ? pd.steerMeshName : pd.meshName;
        if (!loaded(mesh)) continue;
        const int mySlot = slot++;

        Ogre::Quaternion rot = euler(pd.rotDeg);
        Ogre::Vector3 axis; // in mesh coordinates
        if (pd.isSteeringWheel)
        {
            rot = rot * Ogre::Quaternion(Ogre::Degree(-59.0f), Ogre::Vector3::UNIT_X);
            axis = Ogre::Vector3::UNIT_Y;
        }
        else
        {
            const Actor::PropAnimDef* turn = nullptr;
            if (pi < actor.ar_prop_anims.size())
                for (const auto& an : actor.ar_prop_anims[pi])
                    if ((an.source == "steeringwheel" || an.source == "steering") && an.mode.find("rotation") != std::string::npos)
                        turn = &an;
            if (!turn) continue;
            const Ogre::Quaternion rx(Ogre::Degree(pd.rotDeg.x), Ogre::Vector3::UNIT_X), ry(Ogre::Degree(pd.rotDeg.y), Ogre::Vector3::UNIT_Y);
            axis = turn->mode[0] == 'x' ? Ogre::Vector3::UNIT_X
                 : turn->mode[0] == 'y' ? rx.Inverse() * Ogre::Vector3::UNIT_Y
                                        : (ry * rx).Inverse() * Ogre::Vector3::UNIT_Z;
        }
        if (pd.refNode >= actor.ar_num_nodes || pd.xNode >= actor.ar_num_nodes || pd.yNode >= actor.ar_num_nodes) continue;

        // ComputeNodeFrameTransform on the undeformed vehicle
        const Ogre::Vector3 ref = InitNodePos(actor, pd.refNode);
        const Ogre::Vector3 dx = InitNodePos(actor, pd.xNode) - ref, dy = InitNodePos(actor, pd.yNode) - ref;
        const Ogre::Vector3 normal = dy.crossProduct(dx).normalisedCopy(), refX = dx.normalisedCopy();
        const Ogre::Quaternion frame(refX, normal, refX.crossProduct(normal));
        Ogre::Vector3 pos = ref + dx * pd.offset.x + dy * pd.offset.y + normal * pd.offset.z;
        if (pd.isSteeringWheel) pos = pos + frame * euler(pd.rotDeg) * pd.steerOffset;
        rot = frame * rot;

        SteeringWheelInfo w;
        w.propSlot = mySlot;
        w.meshName = mesh;
        w.axis = axis.normalisedCopy();
        if ((rot * w.axis).dotProduct(eye - pos) < 0.0f) w.axis = -w.axis;

        const auto& surfaces = actor.ar_loaded_submeshes.at(mesh);
        const auto radial = [&](const Ogre::Vector3& p) { return (p - w.axis * p.dotProduct(w.axis)).length(); };
        // The rim is what goes all the way round: the median over directions leaves out a column, a stalk or a knob.
        std::array<float, 24> reach{};
        const Ogre::Vector3 side = w.axis.perpendicular().normalisedCopy(), side2 = w.axis.crossProduct(side);
        for (const auto& m : surfaces)
            for (const auto& p : m.positions)
            {
                const float a = std::atan2(p.dotProduct(side2), p.dotProduct(side)) / Ogre::Math::TWO_PI + 0.5f;
                float& r = reach[std::min<size_t>(reach.size() - 1, static_cast<size_t>(a * reach.size()))];
                r = std::max(r, radial(p));
            }
        std::sort(reach.begin(), reach.end());
        const float outer = reach[reach.size() / 2];
        float lo = 1e9f, hi = -1e9f;
        for (const auto& m : surfaces)
            for (const auto& p : m.positions)
                if (radial(p) > outer * 0.90f && radial(p) < outer * 1.02f)
                {
                    lo = std::min(lo, p.dotProduct(w.axis));
                    hi = std::max(hi, p.dotProduct(w.axis));
                }
        if (outer < 0.06f || outer > 0.7f) continue;
        w.center = w.axis * ((lo + hi) * 0.5f);
        w.thickness = hi - lo;
        w.radius = outer - std::min(0.014f, outer * 0.08f); // middle of the rim, not its outer edge

        const Ogre::Vector3 axisWorld = rot * w.axis;
        Ogre::Vector3 up = canon.up - axisWorld * canon.up.dotProduct(axisWorld);
        if (up.squaredLength() < 1e-4f) up = canon.fwd - axisWorld * canon.fwd.dotProduct(axisWorld); // lies flat
        w.upRest = up.normalisedCopy();
        w.up = rot.Inverse() * w.upRest;
        w.local = ToLocal(canon, pos + rot * w.center);
        out.push_back(w);
    }
    const Ogre::Vector3 eyeLocal = ToLocal(canon, eye);
    std::sort(out.begin(), out.end(), [&](const auto& a, const auto& b) {
        return a.local.squaredDistance(eyeLocal) < b.local.squaredDistance(eyeLocal);
    });
    return out;
}

static OccupantTransform Between(const LiveActorFrame& rest, const LiveActorFrame& now)
{
    const auto turn = [&](const Ogre::Vector3& v) { return ToWorldDir(now, ToLocalDir(rest, v)); };
    return {ToWorld(now, ToLocal(rest, Ogre::Vector3::ZERO)), turn(Ogre::Vector3::UNIT_X), turn(Ogre::Vector3::UNIT_Y), turn(Ogre::Vector3::UNIT_Z)};
}

OccupantTransform ComputeOccupantTransform(const Actor& actor)
{
    OccupantTransform t{Ogre::Vector3::ZERO, Ogre::Vector3::UNIT_X, Ogre::Vector3::UNIT_Y, Ogre::Vector3::UNIT_Z};
    if (actor.ar_num_nodes <= 0 || !actor.ar_nodes) return t;
    return Between(ComputeCanonicalInitFrame(actor), ComputeOccupantLiveFrame(actor));
}

OccupantTransform ComputeOccupantTransform(const Actor& actor, const int n[3])
{
    return Between(NodeFrame(InitNodePos(actor, n[0]), InitNodePos(actor, n[1]), InitNodePos(actor, n[2])),
                   NodeFrame(actor.ar_nodes[n[0]].AbsPosition, actor.ar_nodes[n[1]].AbsPosition, actor.ar_nodes[n[2]].AbsPosition));
}

void GetOccupantAxes(const Actor& actor, Ogre::Vector3& forward, Ogre::Vector3& up)
{
    const LiveActorFrame canon = ComputeCanonicalInitFrame(actor);
    forward = canon.fwd;
    up = canon.up;
}

namespace {

// Seats as the file describes them; nothing is guessed.
std::vector<VehicleSeatInfo> SeatsFromSection(const Actor& actor)
{
    std::vector<VehicleSeatInfo> seats;
    const OccupantSection& s = actor.ar_occupants;
    const LiveActorFrame canon = ComputeCanonicalInitFrame(actor);
    const auto wheels = FindSteeringWheels(actor);
    int next = 1; // slot 0 is always the driver
    for (const OccupantSeat& o : s.seats)
    {
        if (o.driver && s.driverOff) continue;
        VehicleSeatInfo info;
        info.slot = o.driver ? 0 : next++;
        info.label = o.name;
        info.localPos = ToLocal(canon, o.hip);
        info.fromSection = true;
        info.isDriver = o.driver;
        info.yawDeg = o.yaw;
        info.reclineDeg = o.recline;
        info.scale = o.scale;
        info.isSingleSeatCab = s.seats.size() == 1;
        info.hasFeet = o.hasLegs;
        if (o.hasLegs)
            for (int i = 0; i < 2; ++i) info.feetLocal[i] = ToLocal(canon, o.legs[i]);
        if (o.wheel == OccupantSeat::WHEEL_MANUAL)
        {
            info.hasSteeringWheel = true;
            info.steerLocal = ToLocal(canon, o.wheelCenter);
        }
        else if (o.wheel == OccupantSeat::WHEEL_AUTO && !wheels.empty())
        {
            info.hasSteeringWheel = true;
            info.steerLocal = wheels.front().local;
        }
        if (info.hasFeet && o.yaw != 0.0f)
        {
            // Feet are drawn in the turned frame of the seat
            CrashDummy d;
            d.baseSeatLocal = info.localPos;
            d.yawDeg = o.yaw;
            const LiveActorFrame turned = TurnToSeat(canon, d);
            for (int i = 0; i < 2; ++i) info.feetLocal[i] = ToLocal(turned, o.legs[i]);
        }
        seats.push_back(info);
    }
    return seats;
}

} // namespace

bool VehicleWantsDriver(const Actor& actor)
{
    const OccupantSection& s = actor.ar_occupants;
    if (s.found)
        return !s.driverOff && std::any_of(s.seats.begin(), s.seats.end(), [](const OccupantSeat& o) { return o.driver; });
    if (actor.ar_cinecam_nodes.empty()) return false;
    std::string ext = actor.m_src_filename.substr(std::min(actor.m_src_filename.size(), actor.m_src_filename.find_last_of('.')));
    for (char& c : ext) c = static_cast<char>(std::tolower(static_cast<unsigned char>(c)));
    return ext != ".trailer" && ext != ".load";
}

std::vector<VehicleSeatInfo> DetectVehicleSeats(const Actor& actor)
{
    std::vector<VehicleSeatInfo> seats;
    if (actor.ar_num_nodes <= 0 || !actor.ar_nodes)
        return seats;
    if (actor.ar_occupants.found)
        return SeatsFromSection(actor);

    const LiveActorFrame initF = ComputeCanonicalInitFrame(actor);
    const bool hasInitPos = actor.ar_initial_node_positions.size() >= static_cast<size_t>(actor.ar_num_nodes);
    auto getNodeInitPos = [&](int idx) -> Ogre::Vector3 {
        return hasInitPos ? actor.ar_initial_node_positions[idx] : actor.ar_nodes[idx].AbsPosition;
    };

    float minX = 1e9f, maxX = -1e9f;
    float minY = 1e9f, maxY = -1e9f;
    float minZ = 1e9f, maxZ = -1e9f;
    int bodyNodes = 0;
    for (int i = 0; i < actor.ar_num_nodes; ++i)
    {
        if (actor.ar_nodes[i].nd_tyre_node || actor.ar_nodes[i].nd_rim_node || actor.ar_nodes[i].nd_cinecam_node)
            continue;
        const Ogre::Vector3 lp = ToLocal(initF, getNodeInitPos(i));
        minX = std::min(minX, lp.x); maxX = std::max(maxX, lp.x);
        minY = std::min(minY, lp.y); maxY = std::max(maxY, lp.y);
        minZ = std::min(minZ, lp.z); maxZ = std::max(maxZ, lp.z);
        ++bodyNodes;
    }
    if (bodyNodes < 4)
    {
        minX = -0.8f; maxX = 0.8f;
        minY = -0.4f; maxY = 1.0f;
        minZ = -1.8f; maxZ = 1.8f;
    }

    Ogre::Vector3 driverEyeLocal(0.0f, 0.55f, 0.10f);
    bool hasDriverCinecam = false;
    if (!actor.ar_cinecam_nodes.empty())
    {
        const int camIdx = std::clamp(actor.ar_driver_camera, 0, static_cast<int>(actor.ar_cinecam_nodes.size()) - 1);
        const NodeNum_t cn = actor.ar_cinecam_nodes[static_cast<size_t>(camIdx)];
        if (cn < actor.ar_num_nodes)
        {
            driverEyeLocal = ToLocal(initF, getNodeInitPos(cn));
            hasDriverCinecam = true;
        }
    }
    if (!hasDriverCinecam)
    {
        const float bodyW = maxX - minX;
        const float lat = (bodyW >= 1.30f) ? -0.34f : 0.0f;
        driverEyeLocal = Ogre::Vector3(
            lat,
            minY + (maxY - minY) * 0.72f,
            minZ + (maxZ - minZ) * 0.54f);
    }

    float cabMinX = 1e9f, cabMaxX = -1e9f;
    float cabRoofY = -1e9f;
    int cabSliceNodes = 0;
    for (int i = 0; i < actor.ar_num_nodes; ++i)
    {
        if (actor.ar_nodes[i].nd_tyre_node || actor.ar_nodes[i].nd_rim_node || actor.ar_nodes[i].nd_cinecam_node)
            continue;
        const Ogre::Vector3 lp = ToLocal(initF, getNodeInitPos(i));
        if (std::abs(lp.z - driverEyeLocal.z) <= 0.75f && lp.y >= driverEyeLocal.y - 0.85f && lp.y <= driverEyeLocal.y + 0.55f)
        {
            cabMinX = std::min(cabMinX, lp.x);
            cabMaxX = std::max(cabMaxX, lp.x);
            if (std::abs(lp.x - driverEyeLocal.x) <= 0.60f)
                cabRoofY = std::max(cabRoofY, lp.y);
            ++cabSliceNodes;
        }
    }
    const float cabinWidth = (cabSliceNodes >= 4) ? (cabMaxX - cabMinX) : (maxX - minX);
    const float bodyLen = maxZ - minZ;

    const bool isSingleSeat = (std::abs(driverEyeLocal.x) < 0.16f) || (cabinWidth < 1.15f);

    // Anchor dummy eyes directly to authentic driver cinecam position (works on ALL official vehicles & mods!)
    float pelvisY = driverEyeLocal.y - 0.575f;
    if (cabRoofY > -1e8f)
        pelvisY = std::min(pelvisY, cabRoofY - 0.715f);
    const Ogre::Vector3 driverPelvis(
        driverEyeLocal.x,
        pelvisY,
        driverEyeLocal.z - 0.06f);

    Ogre::Vector3 steerLocal(driverPelvis.x, driverPelvis.y + 0.28f, driverPelvis.z + 0.44f);
    // Without a wheel within reach the hands rest on the knees.
    bool hasWheel = false;
    for (const auto& w : FindSteeringWheels(actor))
    {
        if (w.local.distance(driverPelvis + Ogre::Vector3(0.0f, 0.36f, 0.0f)) > 0.95f || w.local.z < driverPelvis.z + 0.05f) continue;
        hasWheel = true;
        steerLocal = w.local;
        break;
    }

    VehicleSeatInfo drv;
    drv.slot = 0;
    drv.label = "Driver";
    drv.localPos = driverPelvis;
    drv.isSingleSeatCab = isSingleSeat;
    drv.hasSteeringWheel = hasWheel;
    drv.isDriver = true;
    drv.steerLocal = steerLocal;
    seats.push_back(drv);

    if (!isSingleSeat)
    {
        VehicleSeatInfo pax;
        pax.slot = 1;
        pax.label = "Passenger";
        pax.localPos = Ogre::Vector3(-driverPelvis.x, driverPelvis.y, driverPelvis.z);
        pax.isSingleSeatCab = false;
        pax.hasSteeringWheel = false;
        seats.push_back(pax);

        if (bodyLen >= 3.40f)
        {
            const float rearZ = driverPelvis.z - 0.84f;
            int rearRoofNodes = 0;
            for (int i = 0; i < actor.ar_num_nodes; ++i)
            {
                if (actor.ar_nodes[i].nd_tyre_node || actor.ar_nodes[i].nd_rim_node || actor.ar_nodes[i].nd_cinecam_node)
                    continue;
                const Ogre::Vector3 lp = ToLocal(initF, getNodeInitPos(i));
                if (lp.z <= rearZ + 0.15f && lp.z >= rearZ - 0.70f && lp.y >= driverEyeLocal.y - 0.08f)
                    ++rearRoofNodes;
            }
            if (rearRoofNodes >= 2)
            {
                const float rearLat = std::max(0.28f, std::min(std::abs(driverPelvis.x), cabinWidth * 0.32f));
                const float drvSign = (driverPelvis.x <= 0.0f) ? -1.0f : 1.0f;

                VehicleSeatInfo rl;
                rl.slot = 2;
                rl.label = "Rear Left";
                rl.localPos = Ogre::Vector3(drvSign * rearLat, driverPelvis.y + 0.02f, rearZ);
                rl.isSingleSeatCab = false;
                seats.push_back(rl);

                VehicleSeatInfo rr;
                rr.slot = 3;
                rr.label = "Rear Right";
                rr.localPos = Ogre::Vector3(-drvSign * rearLat, driverPelvis.y + 0.02f, rearZ);
                rr.isSingleSeatCab = false;
                seats.push_back(rr);
            }
        }
    }

    return seats;
}

void SeatCrashDummy(CrashDummy& dummy, const Actor& actor)
{
    dummy.invMass[CrashDummy::N_PELVIS]  = 1.0f / 16.0f;
    dummy.invMass[CrashDummy::N_CHEST]   = 1.0f / 18.0f;
    dummy.invMass[CrashDummy::N_NECK]    = 1.0f / 4.0f;
    dummy.invMass[CrashDummy::N_HEAD]    = 1.0f / 5.0f;
    dummy.invMass[CrashDummy::N_L_ELBOW] = 1.0f / 3.0f;
    dummy.invMass[CrashDummy::N_L_HAND]  = 1.0f / 2.0f;
    dummy.invMass[CrashDummy::N_R_ELBOW] = 1.0f / 3.0f;
    dummy.invMass[CrashDummy::N_R_HAND]  = 1.0f / 2.0f;
    dummy.invMass[CrashDummy::N_L_KNEE]  = 1.0f / 7.0f;
    dummy.invMass[CrashDummy::N_L_FOOT]  = 1.0f / 4.0f;
    dummy.invMass[CrashDummy::N_R_KNEE]  = 1.0f / 7.0f;
    dummy.invMass[CrashDummy::N_R_FOOT]  = 1.0f / 4.0f;

    dummy.ragdollInCabin = false;
    dummy.ejected = false;
    dummy.stillTime = 0.0f;
    dummy.verletDt = 1.0f / 120.0f;
    dummy.ejectGraceTimer = 0.45f;
    dummy.throwTimer = 0.0f;
    dummy.ejectExitTimer = 0.0f;
    dummy.doorLookTimer = 0.0f;
    dummy.doorOpen[0] = dummy.doorOpen[1] = false;
    dummy.peakImpactG = 0.0f;
    dummy.injury.fill(0.0f);
    dummy.bareInjury.fill(0.0f);
    dummy.headPeakG = 0.0f;
    dummy.chestPeakG = 0.0f;
    dummy.airbagCushioned = false;
    dummy.injuryCauses = 0;
    dummy.knock = Ogre::Vector3::ZERO;
    dummy.daze = 0.0f;
    dummy.hardestHit = 0.0f;
    dummy.overTimer = 0.0f;
    dummy.loose = false;

    dummy.pelvisSway = Ogre::Vector3::ZERO;
    dummy.pelvisSwayVel = Ogre::Vector3::ZERO;
    dummy.chestSway = Ogre::Vector3::ZERO;
    dummy.chestSwayVel = Ogre::Vector3::ZERO;
    dummy.headSway = Ogre::Vector3::ZERO;
    dummy.headSwayVel = Ogre::Vector3::ZERO;
    dummy.headPitchWhip = 0.0f;
    dummy.headPitchVel = 0.0f;
    dummy.headRollWhip = 0.0f;
    dummy.headRollVel = 0.0f;
    dummy.armFlailBlend = 0.0f;
    dummy.feetSway = dummy.feetSwayVel = Ogre::Vector3::ZERO;
    dummy.shock = 0.0f;
    for (int side = 0; side < 2; ++side)
    {
        dummy.handOff[side] = dummy.handWait[side] = 0.0f;
        dummy.handTorn[side] = false;
    }
    dummy.spin = Ogre::Vector3::ZERO;
    dummy.hasPrevAxes = false;

    ComputeCabinBoundsForDummy(dummy, actor);
    dummy.belted = HoldOfSeat(dummy, actor) == SeatHold::BELT;

    const Ogre::Vector3 carVel = ComputeActorVelocity(actor);
    dummy.prevCarVel = carVel;
    dummy.smoothedWorldAccel = Ogre::Vector3::ZERO;
    dummy.hasPrevCarVel = true;

    const LiveActorFrame f = SeatFrame(dummy, actor);
    ComposeSeatedNodes(dummy, actor, f);

    const float initDt = 1.0f / 120.0f;
    for (int i = 0; i < CrashDummy::NUM_NODES; ++i)
        dummy.prevPos[i] = dummy.pos[i] - carVel * initDt;
}

float AirbagDeployment::Pressure() const
{
    if (!mask) return 0.f;
    return Smooth(age / 0.045f) * (1.f - Smooth((age - 0.13f) / 0.52f));
}

void StepAirbags(Actor& actor, int index, const std::vector<CrashDummy>& passengers, float dt)
{
    auto& fired = actor.ar_airbags;
    if (fired.mask)
    {
        fired.age = std::min(1.2f, fired.age + dt);
        return;
    }
    const auto& bags = actor.ar_occupants.airbags;
    auto& sensor = actor.ar_airbag_sensor;
    if (actor.GetBike().on || actor.ar_exploded) return;
    if (passengers.empty()) { sensor.sampled = false; return; }

    // Integrate the cabin's velocity change over a short window. A sustained brake
    // application, a landing or a rear impact must not fire a frontal module.
    const auto v = ComputeActorVelocity(actor);
    const auto dv = v - sensor.velocity;
    sensor.velocity = v;
    if (!sensor.sampled || dv.squaredLength() > 110.f * 110.f)
    {
        sensor.sampled = true;
        sensor.impulse = Ogre::Vector3::ZERO;
        return;
    }
    sensor.impulse = sensor.impulse * std::exp(-dt / 0.105f) + dv;
    if (sensor.impulse.squaredLength() < bags.threshold * bags.threshold) return;
    const auto hit = ToLocalDir(ComputeOccupantLiveFrame(actor), sensor.impulse);
    if (-hit.z < bags.threshold || hit.z * hit.z < hit.x * hit.x + hit.y * hit.y) return;

    for (const auto& occupant : passengers)
    {
        if (occupant.actorIdx != index || occupant.ejected || !occupant.anchorHip || occupant.ejectGraceTimer > 0.f) continue;
        for (size_t i = 0; i < bags.modules.size(); ++i)
            if (bags.modules[i].seat == occupant.seatLabel) fired.mask |= 1 << i;
    }
    if (fired.mask) fired.age = std::min(0.02f, dt * 0.5f);
}

void StepCrashDummy(
    CrashDummy& dummy,
    const Actor* hostActor,
    const std::vector<std::unique_ptr<Actor>>& allActors,
    const TerrainHeightQuery* terrain,
    Collisions* collisions,
    float gravity,
    float batchDt)
{
    if (batchDt <= 1e-6f) return;
    batchDt = std::min(batchDt, 0.05f);
    if (dummy.ejectGraceTimer > 0.0f)
        dummy.ejectGraceTimer = std::max(0.0f, dummy.ejectGraceTimer - batchDt);
    if (dummy.ejectExitTimer > 0.0f)
        dummy.ejectExitTimer = std::max(0.0f, dummy.ejectExitTimer - batchDt);

    const bool hasHost = (hostActor != nullptr && hostActor->ar_num_nodes > 0 && hostActor->ar_nodes != nullptr);

    // =========================================================================
    // PATH A: SEATED (SO(3)-Invariant -> ZERO ORBIT / ZERO JITTER!)
    // A person in a belt: a hit throws him into it and he sits up again, a hard one leaves him dazed for some seconds,
    // on the roof he hangs in it. Only a crash of the kind nobody walks away from makes him limp (Path B); without
    // a belt he flies out (Path C).
    // =========================================================================
    if (hasHost && !dummy.ejected && !dummy.ragdollInCabin)
    {
        const LiveActorFrame f = SeatFrame(dummy, *hostActor);
        const Ogre::Vector3 carVel = ComputeActorVelocity(*hostActor);

        if (!FeelVehicle(dummy, carVel, batchDt))
        {
            SeatCrashDummy(dummy, *hostActor);
            return;
        }
        FeelSpin(dummy, f, batchDt);
        const bool rolledOver = (f.up.y < 0.42f);
        const bool hostExploded = hostActor->ar_exploded;
        const bool hostDisassembled = hostActor->ar_disassembled;
        const SeatHold hold = HoldOfSeat(dummy, *hostActor);
        const float severity = HitSeverity(dummy, f, hold);
        dummy.hardestHit = std::max(dummy.hardestHit, severity);

        dummy.overTimer = rolledOver ? dummy.overTimer + batchDt : 0.0f;
        // In a car without the belt: a hit of a town crash throws him into the wheel and the dashboard, a car on its
        // side or roof throws him about inside; out through the windscreen only by a heavy one.
        const bool unbeltedInCabin = hold == SeatHold::NO_BELT && dummy.hasCabinBounds;
        dummy.belted = hold == SeatHold::BELT && !dummy.loose;
        bool triggerRagdoll = false;
        if (dummy.ejectGraceTimer <= 0.0f)
        {
            if (hold == SeatHold::BELT)
            {
                triggerRagdoll = hostExploded || hostDisassembled || severity > 17.0f || FallsToDoor(dummy, *hostActor, f, batchDt);
            }
            else if (unbeltedInCabin)
                triggerRagdoll = hostExploded || hostDisassembled || severity > UNBELTED_THROWN || dummy.overTimer > 0.15f;
            else
                triggerRagdoll = hostExploded || hostDisassembled || rolledOver || severity > (hold == SeatHold::NO_BELT ? 9.5f : 6.0f);
        }

        if (triggerRagdoll)
        {
            const std::array<Ogre::Vector3, CrashDummy::NUM_NODES> pos = dummy.pos;
            ComposeSeatedNodes(dummy, *hostActor, f);
            for (int i = CrashDummy::N_L_ELBOW; i <= CrashDummy::N_R_HAND; ++i)
                if (dummy.handOff[i >= CrashDummy::N_R_ELBOW] > 0.0f) dummy.pos[i] = pos[i];
            const float ragDt = 1.0f / 120.0f;

            if (!hostExploded && !hostDisassembled && (hold == SeatHold::BELT || (unbeltedInCabin && severity <= UNBELTED_EJECTED)))
            {
                // PATH B HANDOFF: senseless until the vehicle is reset or repaired
                dummy.ragdollInCabin = true;
                dummy.verletDt = ragDt;
                dummy.throwTimer = unbeltedInCabin ? UNBELTED_WINDOW : 0.0f;
                // The body goes on at the speed the vehicle had before the hit
                const Ogre::Vector3 launchVel = carVel - ClampVecLen(dummy.knock, 12.0f) * 0.85f;
                for (int i = 0; i < CrashDummy::NUM_NODES; ++i)
                {
                    // Upper body & head carry slightly stronger whip momentum than feet in footwell
                    const float wMul = (i == CrashDummy::N_HEAD || i == CrashDummy::N_NECK || i == CrashDummy::N_CHEST) ? 1.15f :
                                       ((i == CrashDummy::N_L_FOOT || i == CrashDummy::N_R_FOOT) ? 0.45f : 0.90f);
                    const Ogre::Vector3 nodeVel = carVel + (launchVel - carVel) * wMul;
                    dummy.prevPos[i] = dummy.pos[i] - nodeVel * ragDt;
                }
                // Fall through immediately into Path B below!
            }
            else
            {
                // PATH C HANDOFF: Eject cleanly out of vehicle with solid 2-box OBB car collision!
                FlyOut(dummy, *hostActor, f, carVel, severity);
                // Fall through immediately into Path C below!
            }
        }
        else
        {
            LoseHold(dummy, f, batchDt, severity, hold, carVel);
            SwayInSeat(dummy, *hostActor, f, batchDt, severity, false, hold != SeatHold::NO_BELT);
            PoseInSeat(dummy, *hostActor, f, carVel, gravity, batchDt);
            return;
        }
    }

    // The hit goes on growing after it threw him out of the seat: a hard one throws him out of the car.
    if (hasHost && dummy.ragdollInCabin && !dummy.ejected && dummy.throwTimer > 0.0f)
    {
        dummy.throwTimer -= batchDt;
        const LiveActorFrame f = SeatFrame(dummy, *hostActor);
        const Ogre::Vector3 carVel = ComputeActorVelocity(*hostActor);
        if (!FeelVehicle(dummy, carVel, batchDt))
        {
            SeatCrashDummy(dummy, *hostActor);
            return;
        }
        const float severity = HitSeverity(dummy, f, SeatHold::NO_BELT);
        dummy.hardestHit = std::max(dummy.hardestHit, severity);
        if (severity > UNBELTED_EJECTED)
            FlyOut(dummy, *hostActor, f, carVel, severity);
    }

    // =========================================================================
    // PATH B: SENSELESS IN THE BELT; WITHOUT ONE (open door below) A 120 Hz IN-CABIN VERLET RAGDOLL
    // =========================================================================
    if (hasHost && dummy.ragdollInCabin && !dummy.ejected)
    {
        const LiveActorFrame f = SeatFrame(dummy, *hostActor);
        const Ogre::Vector3 carVel = ComputeActorVelocity(*hostActor);
        // If the vehicle explodes or is disassembled while a dummy is slumped/belted in Path B, eject them cleanly!
        if (hostActor->ar_exploded || hostActor->ar_disassembled)
        {
            FlyOut(dummy, *hostActor, f, carVel, hostActor->ar_exploded ? 22.0f : 6.5f);
        }
        else
        {
        dummy.seatWorldPos = ToWorld(f, dummy.baseSeatLocal + dummy.manualOffset);

        // Detect teleport/reset if car moved hugely in one tick
        if (dummy.pos[CrashDummy::N_PELVIS].distance(dummy.seatWorldPos) > 6.0f)
        {
            SeatCrashDummy(dummy, *hostActor);
            return;
        }

        dummy.overTimer = f.up.y < 0.42f ? dummy.overTimer + batchDt : 0.0f;
        const bool wasBelted = dummy.belted;
        FeelSpin(dummy, f, batchDt);
        dummy.belted = HoldOfSeat(dummy, *hostActor) == SeatHold::BELT && !FallsToDoor(dummy, *hostActor, f, batchDt);
        if (dummy.belted)
        {
            if (!FeelVehicle(dummy, carVel, batchDt))
            {
                SeatCrashDummy(dummy, *hostActor);
                return;
            }
            if (RestInCabin(dummy, f, carVel, batchDt, !wasBelted)) return;
            dummy.handOff[0] = dummy.handOff[1] = dummy.shock = 1.0f;
            SwayInSeat(dummy, *hostActor, f, batchDt, 0.0f, true);
            PoseInSeat(dummy, *hostActor, f, carVel, gravity, batchDt);
            return;
        }

        constexpr float RAG_DT = 1.0f / 120.0f;
        const int ragSteps = std::clamp(static_cast<int>(std::round(batchDt / RAG_DT)), 1, 6);
        const float dt = batchDt / static_cast<float>(ragSteps);
        dummy.doorLookTimer -= batchDt;
        if (dummy.doorLookTimer <= 0.0f)
        {
            dummy.doorLookTimer = 0.15f;
            LookForOpenDoors(dummy, *hostActor, f);
        }
        const bool wayOut = dummy.doorOpen[0] || dummy.doorOpen[1];
        if (RestInCabin(dummy, f, carVel, batchDt, wasBelted || wayOut)) return;
        const Cushion cushion(*hostActor, dummy);

        for (int rs = 0; rs < ragSteps; ++rs)
        {
            // Damp in-cabin Verlet velocity RELATIVE to cabin air (carVel), never toward world zero!
            // World-space damping created ~2.7G phantom backward wind at 100 km/h inside a closed cabin.
            const float dtRatio = dt / dummy.verletDt;
            dummy.verletDt = dt;
            const Ogre::Vector3 carDisp = carVel * dt;
            const Ogre::Vector3 gravDisp(0.0f, gravity * dt * dt, 0.0f);
            for (int i = 0; i < CrashDummy::NUM_NODES; ++i)
            {
                const Ogre::Vector3 rawVel = (dummy.pos[i] - dummy.prevPos[i]) * dtRatio;
                Ogre::Vector3 relVel = (rawVel - carDisp) * 0.985f;
                const float rSq = relVel.squaredLength();
                const float maxRelStep = 35.0f * dt;
                if (rSq > maxRelStep * maxRelStep)
                    relVel *= (maxRelStep / std::sqrt(rSq));
                Ogre::Vector3 vel = carDisp + relVel;
                dummy.prevPos[i] = dummy.pos[i];
                dummy.pos[i] += vel + gravDisp;
            }

            for (int iter = 0; iter < 10; ++iter)
                SolveRagdollAnatomicalConstraints(dummy);

            const float nodeRad = 0.075f;
            const Ogre::Vector3 effSeat = dummy.baseSeatLocal + dummy.manualOffset;
            for (int i = 0; i < CrashDummy::NUM_NODES; ++i)
            {
                const float r = (i == CrashDummy::N_HEAD) ? 0.105f :
                                ((i == CrashDummy::N_CHEST || i == CrashDummy::N_PELVIS) ? 0.11f : nodeRad);

                // Per-part interior cabin containment:
                //    - Feet rest on footwell floor (cabMin.y)
                //    - Pelvis rests ON TOP of seat cushion (effSeat.y - 0.11) so it never sinks into floorboard when upright,
                //      while lifting freely up to the roof headliner (cabMax.y) when flipped upside down!
                //    - Chest/Head rest above seat/dash shelf (effSeat.y + 0.04) so slumped dummy stays clearly visible
                //      collapsed over steering wheel / dash (and drops onto roof headliner on rollover!)
                Ogre::Vector3 nMin = dummy.cabMinLocal;
                Ogre::Vector3 nMax = dummy.cabMaxLocal;
                if (i == CrashDummy::N_PELVIS)
                {
                    nMin.y = std::max(nMin.y, effSeat.y - 0.11f);
                }
                else if (i == CrashDummy::N_CHEST || i == CrashDummy::N_NECK || i == CrashDummy::N_HEAD)
                {
                    nMin.y = std::max(nMin.y, effSeat.y + 0.04f);
                }
                else if (i == CrashDummy::N_L_KNEE || i == CrashDummy::N_R_KNEE)
                {
                    nMin.y = std::max(nMin.y, effSeat.y - 0.16f);
                }
                if (wayOut)
                {
                    const float x = ToLocal(f, dummy.pos[i]).x;
                    if ((dummy.doorOpen[0] && x < dummy.cabMinLocal.x) || (dummy.doorOpen[1] && x > dummy.cabMaxLocal.x))
                        continue;                   // through the door already
                    if (dummy.doorOpen[0]) nMin.x -= 2.0f;
                    if (dummy.doorOpen[1]) nMax.x += 2.0f;
                }
                if (cushion.module && (i == CrashDummy::N_HEAD || i == CrashDummy::N_CHEST))
                {
                    const float depth = cushion.Depth(ToLocal(f, dummy.pos[i]), r);
                    if (depth > 0.f)
                    {
                        const auto normal = ToWorldDir(f, cushion.normal);
                        const auto correction = normal * std::min(depth * cushion.pressure, 0.06f);
                        const float closing = std::min(0.f, (dummy.pos[i] - dummy.prevPos[i] - carVel * dt).dotProduct(normal));
                        dummy.pos[i] += correction;
                        dummy.prevPos[i] += correction + normal * (closing * cushion.pressure);
                        dummy.airbagCushioned = true;
                        dummy.injuryCauses |= CrashDummy::CAUSE_AIRBAG;
                    }
                }
                const Ogre::Vector3 preV = (dummy.pos[i] - dummy.prevPos[i]) / dt - carVel;
                ConfineNodeInsideCabin(
                    dummy.pos[i], dummy.prevPos[i], r, f, carVel, nMin, nMax, dt, wayOut ? 0.94f : 0.65f);
                const Ogre::Vector3 postV = (dummy.pos[i] - dummy.prevPos[i]) / dt - carVel;
                const float dvCab = (postV - preV).length();
                if (dvCab > 3.6f)
                {
                    const int iz = InjuryZoneForNode(i);
                    const float bagMul = (dummy.airbagCushioned && (iz == CrashDummy::IZ_HEAD || iz == CrashDummy::IZ_CHEST)) ? 0.48f : 1.0f;
                    const float sev = std::clamp((dvCab - 3.6f) / 11.5f, 0.0f, 1.0f) * bagMul;
                    const float left = GearLeaves(dummy.gear.blow[static_cast<size_t>(i)], sev);
                    AddZoneInjury(dummy, iz, sev, dummy.gear.blow[static_cast<size_t>(i)]);
                    dummy.injuryCauses |= CrashDummy::CAUSE_CABIN;
                    if (iz == CrashDummy::IZ_HEAD) dummy.headPeakG = std::max(dummy.headPeakG, dvCab * 6.5f * bagMul * left);
                    else if (iz == CrashDummy::IZ_CHEST) dummy.chestPeakG = std::max(dummy.chestPeakG, dvCab * 5.2f * bagMul * left);
                }
            }
        }

        const float hipX = ToLocal(f, dummy.pos[CrashDummy::N_PELVIS]).x;
        if ((dummy.doorOpen[0] && hipX < dummy.cabMinLocal.x) || (dummy.doorOpen[1] && hipX > dummy.cabMaxLocal.x))
        {
            dummy.ragdollInCabin = false;           // from here on a body outside, at the speed it has
            dummy.ejected = true;
            dummy.ejectExitTimer = 0.35f;
        }

        UpdateRagdollHeadOrientation(dummy);
        return;
        }
    }

    // =========================================================================
    // PATH C: EJECTED FREE-FLYING 12-NODE 120 Hz VERLET RAGDOLL + SOLID 2-BOX CAR OBB COLLISION
    // =========================================================================
    dummy.ejected = true;
    dummy.belted = false;
    constexpr float RAG_DT = 1.0f / 120.0f;
    const int ragSteps = std::clamp(static_cast<int>(std::round(batchDt / RAG_DT)), 1, 6);
    const float dt = batchDt / static_cast<float>(ragSteps);

    std::vector<VehicleHullOBB> hulls;
    hulls.reserve(allActors.size());
    for (size_t ai = 0; ai < allActors.size(); ++ai)
    {
        const Actor* act = allActors[ai].get();
        if (!act || act->ar_num_nodes <= 0) continue;
        VehicleHullOBB hull;
        if (BuildVehicleHullOBB(static_cast<int>(ai), *act, hull))
            hulls.push_back(hull);
    }

    if (dummy.ejectExitTimer > 0.0f)
    {
        for (const auto& h : hulls)
        {
            if (h.actorIdx == dummy.actorIdx && h.hasUpper)
            {
                const Ogre::Vector3 pelvLoc = ToLocal(h.frame, dummy.pos[CrashDummy::N_PELVIS]);
                if (pelvLoc.x < h.upperMin.x - 0.12f || pelvLoc.x > h.upperMax.x + 0.12f ||
                    pelvLoc.y > h.upperMax.y + 0.12f ||
                    pelvLoc.z < h.upperMin.z - 0.12f || pelvLoc.z > h.upperMax.z + 0.12f)
                {
                    dummy.ejectExitTimer = 0.0f;
                }
                break;
            }
        }
    }

    // Physically calibrated Coulomb ground/surface friction (120 Hz):
    // Previous v *= 0.80 per 1/120s step wiped 98% of speed in 0.15s like superglue.
    // Real asphalt friction (mu ~ 0.60) slows touching nodes proportionally to normal impulse + g*dt,
    // which naturally induces realistic tumbling, rolling, and sliding to a gradual stop.
    auto applyGroundContact = [&dummy, gravity, dt](int nodeIdx, Ogre::Vector3& p, Ogre::Vector3& prevP, const Ogre::Vector3& nrm, float muSlide, float cushion = 1.0f) {
        Ogre::Vector3 v = p - prevP;
        const float vn = v.dotProduct(nrm);
        Ogre::Vector3 vt = v - nrm * vn;
        const float vtLen = vt.length();
        float vnOut = vn;
        float normalImpulse = std::fabs(gravity) * dt * dt;
        if (vn < 0.0f)
        {
            const float impactSpeed = -vn / dt;
            const float effImpact = impactSpeed * cushion;
            if (effImpact > 4.2f)
            {
                const int iz = InjuryZoneForNode(nodeIdx);
                const float sev = std::clamp((effImpact - 4.2f) / 13.5f, 0.0f, 1.0f);
                const float guard = dummy.gear.blow[static_cast<size_t>(nodeIdx)];
                AddZoneInjury(dummy, iz, sev * 0.90f, guard);
                if (iz == CrashDummy::IZ_HEAD)
                {
                    AddZoneInjury(dummy, CrashDummy::IZ_NECK, sev * 0.45f, dummy.gear.blow[CrashDummy::N_NECK]);
                    dummy.headPeakG = std::max(dummy.headPeakG, effImpact * 7.2f * GearLeaves(guard, sev));
                }
                else if (iz == CrashDummy::IZ_CHEST)
                {
                    dummy.chestPeakG = std::max(dummy.chestPeakG, effImpact * 5.8f * GearLeaves(guard, sev));
                }
                dummy.injuryCauses |= CrashDummy::CAUSE_GROUND;
            }
            const float restit = (impactSpeed > 2.2f) ? std::min(0.28f, (impactSpeed - 2.2f) * 0.038f) * cushion * cushion : 0.0f;
            vnOut = -vn * restit;
            normalImpulse += (-vn) * (1.0f + restit);
        }
        if (vtLen > 1e-6f)
        {
            const float frictionDrop = muSlide * normalImpulse;
            if (vtLen <= frictionDrop)
                vt = Ogre::Vector3::ZERO;
            else
                vt *= (1.0f - frictionDrop / vtLen);
        }
        if (vtLen < 0.18f * dt)
            vt *= 0.88f;
        prevP = p - (vt + nrm * vnOut);
    };

    for (int rs = 0; rs < ragSteps; ++rs)
    {
        // Realistic aerodynamic drag (~9%/s) instead of 34%/s syrupy air damping.
        const float damping = 0.9992f * dt / dummy.verletDt;
        dummy.verletDt = dt;
        const Ogre::Vector3 gravDisp(0.0f, gravity * dt * dt, 0.0f);
        for (int i = 0; i < CrashDummy::NUM_NODES; ++i)
        {
            Ogre::Vector3 vel = (dummy.pos[i] - dummy.prevPos[i]) * damping;
            const float vSq = vel.squaredLength();
            const float maxStep = 65.0f * dt;
            if (vSq > maxStep * maxStep)
                vel *= (maxStep / std::sqrt(vSq));
            dummy.prevPos[i] = dummy.pos[i];
            dummy.pos[i] += vel + gravDisp;
        }

        for (int iter = 0; iter < 10; ++iter)
            SolveRagdollAnatomicalConstraints(dummy);

        const float nodeRad = 0.085f;
        for (int i = 0; i < CrashDummy::NUM_NODES; ++i)
        {
            const float r = (i == CrashDummy::N_HEAD) ? 0.11f : ((i == CrashDummy::N_CHEST || i == CrashDummy::N_PELVIS) ? 0.12f : nodeRad);
            Ogre::Vector3& p = dummy.pos[i];

            for (const auto& h : hulls)
            {
                if (p.x < h.worldMin.x - r - 0.35f || p.x > h.worldMax.x + r + 0.35f ||
                    p.y < h.worldMin.y - r - 0.35f || p.y > h.worldMax.y + r + 0.35f ||
                    p.z < h.worldMin.z - r - 0.35f || p.z > h.worldMax.z + r + 0.35f)
                    continue;

                if (h.actorIdx == dummy.actorIdx && dummy.ejectExitTimer > 0.0f)
                    continue;

                CollideNodeWithLocalBox(p, dummy.prevPos[i], r, h.frame, h.vel, h.lowerMin, h.lowerMax, dt, true);
                if (h.hasUpper)
                    CollideNodeWithLocalBox(p, dummy.prevPos[i], r, h.frame, h.vel, h.upperMin, h.upperMax, dt, true);
            }

            if (terrain != nullptr)
            {
                const float baseY = terrain->getHeightAt(p.x, p.z);
                bool handledSnow = false;
                if (collisions != nullptr && collisions->snowField().active())
                {
                    SnowField& snow = collisions->snowField();
                    const float d0 = snow.fresh(p.x, p.z);
                    if (d0 > 0.025f)
                    {
                        handledSnow = true;
                        const float curLeft = snow.left(p.x, p.z);
                        const float snowTopY = baseY + d0 * curLeft;
                        const float snowFloorY = baseY + d0 * SnowField::FLOOR;
                        const float nodeBottom = p.y - r;
                        if (nodeBottom < snowTopY)
                        {
                            // Carve a visible human-width dent/furrow into the live SnowField!
                            const float pressFrac = std::clamp((nodeBottom - baseY) / d0, SnowField::FLOOR, 1.0f);
                            if (pressFrac + 0.015f < curLeft)
                            {
                                snow.press(p.x, p.z, pressFrac);
                                const float sRad = std::max(r, SnowField::FINE * 0.9f);
                                const float rimFrac = std::min(1.0f, pressFrac + 0.12f);
                                snow.press(p.x + sRad, p.z, rimFrac);
                                snow.press(p.x - sRad, p.z, rimFrac);
                                snow.press(p.x, p.z + sRad, rimFrac);
                                snow.press(p.x, p.z - sRad, rimFrac);
                            }

                            // Soft snowdrift cushion: progressive upward support + plowing resistance
                            const float softSpan = std::max(0.06f, d0 * (1.0f - SnowField::FLOOR));
                            const float sinkFrac = std::clamp((snowTopY - nodeBottom) / softSpan, 0.0f, 1.0f);
                            Ogre::Vector3 v = p - dummy.prevPos[i];
                            // Upward compacted-snow support decelerates fall smoothly (gentle falls rest in the drift!)
                            const float supportDisp = std::fabs(gravity) * (0.42f + 1.48f * sinkFrac) * dt * dt;
                            v.y += supportDisp;
                            if (v.y < 0.0f)
                                v.y *= (1.0f - (0.08f + 0.16f * sinkFrac));
                            const float plowDrag = 1.0f - (0.025f + 0.055f * sinkFrac);
                            v.x *= plowDrag;
                            v.z *= plowDrag;
                            dummy.prevPos[i] = p - v;

                            // Never sink below packed snow floor -> dummy lies visibly inside its carved snow hollow!
                            const float floorNodeY = snowFloorY + r;
                            if (p.y < floorNodeY)
                            {
                                p.y = floorNodeY;
                                const float snowCushion = std::clamp(1.0f - d0 * 1.15f, 0.30f, 0.92f);
                                applyGroundContact(i, p, dummy.prevPos[i], Ogre::Vector3::UNIT_Y, 0.80f, snowCushion);
                            }
                        }
                    }
                }
                if (!handledSnow)
                {
                    const float gy = baseY + r;
                    if (p.y < gy)
                    {
                        p.y = gy;
                        applyGroundContact(i, p, dummy.prevPos[i], Ogre::Vector3::UNIT_Y, 0.58f, 1.0f);
                    }
                }
            }

            if (collisions != nullptr)
            {
                Ogre::Vector3 hitNorm = Ogre::Vector3::ZERO;
                float hitPen = 0.0f;
                ground_model_t* gm = nullptr;
                if (collisions->queryPointCollision(p, r, hitNorm, hitPen, gm) && hitPen > 0.0f)
                {
                    p += hitNorm * hitPen;
                    applyGroundContact(i, p, dummy.prevPos[i], hitNorm, 0.58f);
                }
                (void)gm;
            }
        }
    }

    UpdateRagdollHeadOrientation(dummy);
}

struct VehicleHulls::Data { std::vector<VehicleHullOBB> list; };

VehicleHulls::VehicleHulls(const std::vector<const Actor*>& actors) : m_data(std::make_unique<Data>())
{
    for (const Actor* a : actors)
    {
        VehicleHullOBB hull;
        if (BuildVehicleHullOBB(0, *a, hull)) m_data->list.push_back(hull);
    }
}

VehicleHulls::~VehicleHulls() = default;

bool VehicleHulls::Inside(const Ogre::Vector3& p, float r) const
{
    const auto in = [r](const Ogre::Vector3& q, const Ogre::Vector3& lo, const Ogre::Vector3& hi) {
        return q.x > lo.x - r && q.y > lo.y - r && q.z > lo.z - r && q.x < hi.x + r && q.y < hi.y + r && q.z < hi.z + r;
    };
    for (const auto& h : m_data->list)
    {
        const Ogre::Vector3 q = ToLocal(h.frame, p);
        if (in(q, h.lowerMin, h.lowerMax) || (h.hasUpper && in(q, h.upperMin, h.upperMax))) return true;
    }
    return false;
}

void VehicleHulls::PushOut(Ogre::Vector3& p, Ogre::Vector3& prev, float r, float dt) const
{
    for (const auto& h : m_data->list)
    {
        CollideNodeWithLocalBox(p, prev, r, h.frame, h.vel, h.lowerMin, h.lowerMax, dt, false);
        if (h.hasUpper) CollideNodeWithLocalBox(p, prev, r, h.frame, h.vel, h.upperMin, h.upperMax, dt, false);
    }
}

} // namespace RoR
