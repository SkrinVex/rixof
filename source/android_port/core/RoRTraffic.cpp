/*
    This source file is part of Rixof (Rigs of Rods Godot port).

    Traffic cars. See the comment on Actor::TrafficShape (RoRActor.h).

    Life of a traffic car:
      1. SpawnTrafficVehicleAt: a normal local actor, flagged m_traffic.
      2. The game lets it settle (a few hundred substeps) and calls TrafficCaptureShape: the
         settled node positions are stored in the car's own frame.
      3. TrafficSetKinematic(true): NETWORKED_OK state. Every frame TrafficDrive places that
         rigid shape on the ground along the game's path (terrain-following pitch / roll,
         spinning and steering wheels, node velocities for collisions). No physics cost.
      4. A local vehicle hits it -> RunSubsteps wakes it (TrafficWake): LOCAL_SIMULATED soft
         body from that moment, so the crash is real. PopTrafficWakeEvents tells the game.
      5. TrafficRestore: repaired and kinematic again (recycled out of the player's sight).
*/

#include "RoRWorld.h"
#include "RoRActor.h"

#include <algorithm>
#include <cmath>
#include <cstring>
#include <deque>
#include <numeric>
#include <unordered_map>

using namespace Ogre;
using namespace RoR;

namespace {

Vector3 rotate_about(const Vector3& v, const Vector3& k, float ang)
{
    const float c = std::cos(ang), s = std::sin(ang);
    return v * c + k.crossProduct(v) * s + k * (k.dotProduct(v) * (1.0f - c));
}

} // namespace

// ---------------------------------------------------------------------------------- Actor

bool Actor::CaptureTrafficShape()
{
    TrafficShape& sh = m_traffic_shape;
    sh = TrafficShape();
    if (ar_num_nodes <= 0 || !ar_nodes)
        return false;

    // Frame from the car itself: forward, up, and the wheel centres as origin.
    Vector3 fwd = GetDirection();
    Vector3 up = GetUp();
    if (fwd.squaredLength() < 1e-6f || up.squaredLength() < 1e-6f)
        return false;
    fwd.normalise();
    up = up - fwd * up.dotProduct(fwd);
    if (up.squaredLength() < 1e-6f)
        up = Vector3::UNIT_Y;
    up.normalise();
    if (up.y < 0.0f)
        up = -up;
    Vector3 right = up.crossProduct(fwd);
    right.normalise();

    Vector3 origin = Vector3::ZERO;
    int nw = 0;
    float rsum = 0.0f;
    for (int w = 0; w < ar_num_wheels; ++w)
    {
        const wheel_t& wh = ar_wheels[w];
        if (!wh.wh_axis_node_0 || !wh.wh_axis_node_1 || wh.wh_is_detached)
            continue;
        origin += (wh.wh_axis_node_0->AbsPosition + wh.wh_axis_node_1->AbsPosition) * 0.5f;
        rsum += wh.wh_radius;
        nw++;
    }
    if (nw == 0)
    {
        origin = m_avg_node_position;
        rsum = 0.35f;
        nw = 1;
    }
    else
    {
        origin /= static_cast<float>(nw);
    }

    auto toLocal = [&](const Vector3& p) {
        const Vector3 d = p - origin;
        return Vector3(d.dotProduct(right), d.dotProduct(up), d.dotProduct(fwd));
    };

    sh.local.resize(ar_num_nodes);
    sh.isWheelNode.assign(ar_num_nodes, 0);
    for (int i = 0; i < ar_num_nodes; ++i)
        sh.local[i] = toLocal(ar_nodes[i].AbsPosition);

    float minZ = 1e9f, maxZ = -1e9f, minX = 1e9f, maxX = -1e9f;
    float contact = 0.0f;
    for (int w = 0; w < ar_num_wheels; ++w)
    {
        const wheel_t& wh = ar_wheels[w];
        if (!wh.wh_axis_node_0 || !wh.wh_axis_node_1 || wh.wh_is_detached)
            continue;
        TrafficWheel tw;
        const Vector3 a0 = toLocal(wh.wh_axis_node_0->AbsPosition);
        const Vector3 a1 = toLocal(wh.wh_axis_node_1->AbsPosition);
        tw.center = (a0 + a1) * 0.5f;
        tw.axis = a1 - a0;
        if (tw.axis.squaredLength() < 1e-8f)
            tw.axis = Vector3::UNIT_X;
        tw.axis.normalise();
        if (tw.axis.x < 0.0f)
            tw.axis = -tw.axis;
        tw.radius = std::max(0.1f, wh.wh_radius);
        tw.front = tw.center.z > 0.0f;
        auto addNode = [&](const node_t* n) {
            if (!n) return;
            const int idx = static_cast<int>(n - ar_nodes);
            if (idx < 0 || idx >= ar_num_nodes || sh.isWheelNode[idx]) return;
            sh.isWheelNode[idx] = 1;
            tw.nodes.push_back(idx);
            tw.rel.push_back(sh.local[idx] - tw.center);
        };
        for (int j = 0; j < wh.wh_num_nodes; ++j)
            addNode(wh.wh_nodes[j]);
        for (int j = 0; j < wh.wh_num_rim_nodes; ++j)
            addNode(wh.wh_rim_nodes[j]);
        auto addAxisCandidate = [&](const node_t* n) {
            if (!n) return;
            const int idx = static_cast<int>(n - ar_nodes);
            if (idx < 0 || idx >= ar_num_nodes || sh.isWheelNode[idx]) return;
            tw.axisNodes.push_back(idx);
            tw.axisRel.push_back(sh.local[idx] - tw.center);
        };
        addAxisCandidate(wh.wh_axis_node_0);
        addAxisCandidate(wh.wh_axis_node_1);
        minZ = std::min(minZ, tw.center.z);
        maxZ = std::max(maxZ, tw.center.z);
        minX = std::min(minX, tw.center.x);
        maxX = std::max(maxX, tw.center.x);
        contact += tw.center.y - tw.radius;
        sh.wheels.push_back(std::move(tw));
    }
    if (!sh.wheels.empty())
    {
        contact /= static_cast<float>(sh.wheels.size());
        sh.groundOffset = -contact;   // origin is at local y = 0
        sh.halfWheelbase = std::max(0.5f, (maxZ - minZ) * 0.5f);
        sh.halfTrack = std::max(0.4f, (maxX - minX) * 0.5f);
        sh.wheelbase = sh.halfWheelbase * 2.0f;
        // Steering wheels: the front axle only (rear wheels of long trucks stay straight).
        for (auto& tw : sh.wheels)
        {
            tw.front = tw.center.z > maxZ - 0.35f && maxZ - minZ > 0.5f;
            if (tw.front)
            {
                std::vector<int> keptNodes;
                std::vector<Vector3> keptRel;
                for (size_t k = 0; k < tw.axisNodes.size(); ++k)
                {
                    const int idx = tw.axisNodes[k];
                    if (sh.isWheelNode[idx]) continue;
                    sh.isWheelNode[idx] = 1;
                    keptNodes.push_back(idx);
                    keptRel.push_back(tw.axisRel[k]);
                }
                tw.axisNodes.swap(keptNodes);
                tw.axisRel.swap(keptRel);
            }
            else
            {
                tw.axisNodes.clear();
                tw.axisRel.clear();
            }
        }
    }
    else
    {
        sh.groundOffset = rsum / static_cast<float>(nw);
    }
    sh.ready = true;
    m_traffic_pose_valid = false;
    return true;
}

void Actor::ApplyTrafficPose(const Vector3& origin, const Vector3& right, const Vector3& up,
                             const Vector3& fwd, const Vector3& vel, float steerRad, float wheelOmega, float dt)
{
    const TrafficShape& sh = m_traffic_shape;
    if (!sh.ready || static_cast<int>(sh.local.size()) != ar_num_nodes)
        return;
    m_traffic_wheel_angle = std::fmod(m_traffic_wheel_angle + wheelOmega * dt, 6.28318530718f * 64.0f);

    auto toWorld = [&](const Vector3& l) { return origin + right * l.x + up * l.y + fwd * l.z; };
    auto dirWorld = [&](const Vector3& l) { return right * l.x + up * l.y + fwd * l.z; };

    Vector3 bmin(1e30f, 1e30f, 1e30f), bmax(-1e30f, -1e30f, -1e30f);
    ar_origin = origin;
    for (int i = 0; i < ar_num_nodes; ++i)
    {
        if (sh.isWheelNode[i])
            continue;
        node_t& nd = ar_nodes[i];
        nd.AbsPosition = toWorld(sh.local[i]);
        nd.RelPosition = nd.AbsPosition - ar_origin;
        nd.Velocity = vel;
        nd.Forces = Vector3::ZERO;
        bmin.makeFloor(nd.AbsPosition);
        bmax.makeCeil(nd.AbsPosition);
    }
    const Vector3 upL(0.0f, 1.0f, 0.0f);
    for (const TrafficWheel& tw : sh.wheels)
    {
        const float steer = tw.front ? steerRad : 0.0f;
        const Vector3 axisL = (steer != 0.0f) ? rotate_about(tw.axis, upL, steer) : tw.axis;
        const Vector3 centerW = toWorld(tw.center);
        const Vector3 omegaW = dirWorld(axisL) * wheelOmega;
        for (size_t j = 0; j < tw.nodes.size(); ++j)
        {
            Vector3 r = rotate_about(tw.rel[j], tw.axis, m_traffic_wheel_angle);
            if (steer != 0.0f)
                r = rotate_about(r, upL, steer);
            node_t& nd = ar_nodes[tw.nodes[j]];
            const Vector3 rw = dirWorld(r);
            nd.AbsPosition = centerW + rw;
            nd.RelPosition = nd.AbsPosition - ar_origin;
            nd.Velocity = vel + omegaW.crossProduct(rw);
            nd.Forces = Vector3::ZERO;
            bmin.makeFloor(nd.AbsPosition);
            bmax.makeCeil(nd.AbsPosition);
        }
        // Front hub/axis nodes steer with the tyre (without spinning) so rims stay aligned with tyres!
        for (size_t j = 0; j < tw.axisNodes.size(); ++j)
        {
            const Vector3 r = (steer != 0.0f) ? rotate_about(tw.axisRel[j], upL, steer) : tw.axisRel[j];
            node_t& nd = ar_nodes[tw.axisNodes[j]];
            nd.AbsPosition = centerW + dirWorld(r);
            nd.RelPosition = nd.AbsPosition - ar_origin;
            nd.Velocity = vel;
            nd.Forces = Vector3::ZERO;
            bmin.makeFloor(nd.AbsPosition);
            bmax.makeCeil(nd.AbsPosition);
        }
    }
    ar_bounding_box = AxisAlignedBox(bmin, bmax);
    m_avg_node_position = origin;
}

void Actor::TrafficWake()
{
    if (ar_state != ActorState::NETWORKED_OK)
        return;
    SetNetworked(false);               // LOCAL_SIMULATED; nodes keep their kinematic positions / velocities
    m_traffic_pose_valid = false;
    m_traffic_wake_pending = false;
    m_rigid_dirty = true;
    for (int i = 0; i < ar_num_nodes; ++i)
        ar_nodes[i].Forces = Vector3::ZERO;
    SetThrottle(0.0f);
    SetBrake(0.0f);
}

// ---------------------------------------------------------------------------------- World

int RoRWorld::SpawnTrafficVehicleAt(const std::string& truckText, const std::string& filename, const Vector3& worldPos, float yawRad)
{
    if (static_cast<int>(m_actors.size()) >= MAX_WORLD_ACTORS)
        return -1;
    Vector3 dummyPos;
    auto actor = CreateGroundedActor(truckText, filename, worldPos.x, worldPos.z, 0.0f, dummyPos);
    if (!actor)
        return -1;
    const float surfY = GetSurfaceHeightAt(worldPos.x, worldPos.z, worldPos.y + 4.0f);
    const Vector3 targetGround(worldPos.x, std::max(worldPos.y, surfY), worldPos.z);
    const Quaternion q(Radian(yawRad), Vector3::UNIT_Y);
    const Vector3 sp = actor->ComputeSpawnPosForTarget(targetGround, q);
    actor->ResetPosition(sp, q);
    actor->m_traffic = true;
    m_actors.push_back(std::move(actor));
    m_actor_spawn_positions.push_back(sp);
    m_actor_spawn_rotations.push_back(q);
    return static_cast<int>(m_actors.size()) - 1;
}

bool RoRWorld::TrafficCaptureShape(int actorIdx)
{
    Actor* a = GetActorAt(actorIdx);
    return a && a->m_traffic && a->CaptureTrafficShape();
}

bool RoRWorld::TrafficSetKinematic(int actorIdx, bool kinematic)
{
    Actor* a = GetActorAt(actorIdx);
    if (!a || !a->m_traffic)
        return false;
    if (kinematic)
    {
        if (!a->m_traffic_shape.ready && !a->CaptureTrafficShape())
            return false;
        if (a->ar_state != ActorState::NETWORKED_OK)
            a->SetNetworked(true);
        a->m_traffic_pose_valid = false;
    }
    else if (a->ar_state == ActorState::NETWORKED_OK)
    {
        a->TrafficWake();
    }
    return true;
}

void RoRWorld::TrafficSetGhost(int actorIdx, bool ghost)
{
    if (Actor* a = GetActorAt(actorIdx))
        if (a->m_traffic)
            a->m_traffic_ghost = ghost;
}

bool RoRWorld::IsTrafficActor(int actorIdx) const
{
    const Actor* a = GetActorAt(actorIdx);
    return a && a->m_traffic;
}

bool RoRWorld::IsTrafficKinematic(int actorIdx) const
{
    const Actor* a = GetActorAt(actorIdx);
    return a && a->m_traffic && a->ar_state == ActorState::NETWORKED_OK;
}

Vector3 RoRWorld::TrafficDrive(int actorIdx, float x, float z, float yaw, float speed, float steerRad, float dt, float refY,
                               Vector3* outRight, Vector3* outUp, Vector3* outFwd)
{
    Actor* a = GetActorAt(actorIdx);
    if (!a || !a->m_traffic || a->ar_state != ActorState::NETWORKED_OK || !a->m_traffic_shape.ready)
        return Vector3(x, refY, z);
    const auto& sh = a->m_traffic_shape;
    const Vector3 fwdH(std::sin(yaw), 0.0f, std::cos(yaw));
    const Vector3 rightH(std::cos(yaw), 0.0f, -std::sin(yaw));
    // Ground under the four wheel corners; search from just above the car so bridges and
    // tunnels pick the right level.
    const float probe = (a->m_traffic_pose_valid ? a->m_traffic_y : refY) + 3.0f;
    auto h = [&](float fz, float rx) {
        const float px = x + fwdH.x * fz + rightH.x * rx;
        const float pz = z + fwdH.z * fz + rightH.z * rx;
        return GetSurfaceHeightAt(px, pz, probe);
    };
    const float hw = sh.halfWheelbase, ht = sh.halfTrack;
    const float fl = h(hw, -ht), fr = h(hw, ht), rl = h(-hw, -ht), rr = h(-hw, ht);
    const float hMid = (fl + fr + rl + rr) * 0.25f;
    const float slopeF = ((fl + fr) - (rl + rr)) * 0.5f / (2.0f * hw);
    const float slopeR = ((fr + rr) - (fl + rl)) * 0.5f / (2.0f * ht);
    Vector3 upT = Vector3::UNIT_Y - fwdH * slopeF - rightH * slopeR;
    upT.normalise();

    // Smooth the ground: cobbles and mesh seams must not shake the body.
    if (!a->m_traffic_pose_valid || std::fabs(hMid - a->m_traffic_y) > 2.0f || dt <= 0.0f)
    {
        a->m_traffic_y = hMid;
        a->m_traffic_up = upT;
    }
    else
    {
        const float ky = std::min(1.0f, dt * 14.0f);
        const float ku = std::min(1.0f, dt * 9.0f);
        a->m_traffic_y += (hMid - a->m_traffic_y) * ky;
        a->m_traffic_up = a->m_traffic_up + (upT - a->m_traffic_up) * ku;
        a->m_traffic_up.normalise();
    }
    a->m_traffic_pose_valid = true;

    const Vector3 up = a->m_traffic_up;
    Vector3 fwd = fwdH - up * fwdH.dotProduct(up);
    fwd.normalise();
    Vector3 right = up.crossProduct(fwd);
    right.normalise();
    const Vector3 ground(x, a->m_traffic_y, z);
    const Vector3 origin = ground + up * sh.groundOffset;
    float rAvg = 0.0f;
    for (const auto& tw : sh.wheels)
        rAvg += tw.radius;
    rAvg = sh.wheels.empty() ? 0.35f : rAvg / static_cast<float>(sh.wheels.size());
    a->ApplyTrafficPose(origin, right, up, fwd, fwd * speed, steerRad, speed / rAvg, dt);
    if (outRight) *outRight = right;
    if (outUp) *outUp = up;
    if (outFwd) *outFwd = fwd;
    return origin;
}

void RoRWorld::TrafficControls(int actorIdx, float throttle, float brake, float steer)
{
    Actor* a = GetActorAt(actorIdx);
    if (!a || !a->m_traffic || a->ar_state != ActorState::LOCAL_SIMULATED)
        return;
    a->SetThrottle(throttle);
    a->SetBrake(brake);
    a->SetSteering(steer);
}

bool RoRWorld::TrafficRestore(int actorIdx, const Vector3& worldPos, float yawRad)
{
    Actor* a = GetActorAt(actorIdx);
    if (!a || !a->m_traffic)
        return false;
    const Quaternion q(Radian(yawRad), Vector3::UNIT_Y);
    const float surfY = GetSurfaceHeightAt(worldPos.x, worldPos.z, worldPos.y + 4.0f);
    const Vector3 sp = a->ComputeSpawnPosForTarget(Vector3(worldPos.x, std::max(worldPos.y, surfY), worldPos.z), q);
    a->ResetPosition(sp, q);     // repairs every beam and node
    if (a->ar_state != ActorState::NETWORKED_OK)
        a->SetNetworked(true);
    a->m_traffic_pose_valid = false;
    a->m_traffic_wake_pending = false;
    return true;
}

std::vector<int> RoRWorld::PopTrafficWakeEvents()
{
    std::lock_guard<std::mutex> lk(m_traffic_mutex);
    std::vector<int> out;
    out.swap(m_traffic_wake_events);
    return out;
}

// ---------------------------------------------------------------------------------- Road scan

namespace {

float road_class(const char* name, bool tracks)
{
    std::string n(name ? name : "");
    for (auto& c : n) c = static_cast<char>(std::tolower(static_cast<unsigned char>(c)));
    auto has = [&](const char* k) { return n.find(k) != std::string::npos; };
    if (has("asphalt") || has("concrete") || has("road") || has("tarmac") || has("street") || has("highway"))
        return 1.0f;
    if (tracks && (has("gravel") || has("cobble") || has("paved") || has("dirt") || has("track")))
        return 0.6f;
    return 0.0f;
}

} // namespace

std::vector<RoRWorld::TrafficRoad> RoRWorld::TrafficScanRoads(float cx, float cz, float radius, float cell, bool includeTracks) const
{
    std::vector<TrafficRoad> roads;
    const Collisions* col = m_collisions.get();
    if (!col || radius < 20.0f)
        return roads;
    cell = std::clamp(cell, 2.0f, 8.0f);
    const int N = std::clamp(static_cast<int>(std::ceil(2.0f * radius / cell)), 16, 640);
    const float x0 = cx - 0.5f * cell * static_cast<float>(N);
    const float z0 = cz - 0.5f * cell * static_cast<float>(N);
    auto idx = [N](int i, int j) { return j * N + i; };
    auto wx = [&](int i) { return x0 + (static_cast<float>(i) + 0.5f) * cell; };
    auto wz = [&](int j) { return z0 + (static_cast<float>(j) + 0.5f) * cell; };

    // 1. Sample: top surface, its ground model, slope.
    std::vector<float> h(static_cast<size_t>(N) * N, 0.0f), cls(static_cast<size_t>(N) * N, 0.0f);
    std::vector<uint8_t> grounded(static_cast<size_t>(N) * N, 0);
    for (int j = 0; j < N; ++j)
        for (int i = 0; i < N; ++i)
        {
            const float px = wx(i), pz = wz(j);
            const float th = GetTerrainHeightAt(px, pz);
            const Vector3 start(px, th + 40.0f, pz);
            float dist = 0.0f;
            Vector3 nrm = Vector3::UNIT_Y;
            ground_model_t* gm = nullptr;
            if (!col->raycastDown(start, Vector3(0.0f, -1.0f, 0.0f), 80.0f, dist, nrm, gm) || !gm)
                continue;
            const float sy = start.y - dist;
            const size_t k = static_cast<size_t>(idx(i, j));
            h[k] = sy;
            if (nrm.y < 0.88f)       // steeper than ~28 degrees: not a road
                continue;
            if (m_has_water && sy < m_water_line + 0.3f)
                continue;
            cls[k] = road_class(gm->name, includeTracks);
            grounded[k] = (sy - th) < 1.2f ? 1 : 0;
        }

    // 2. Keep road cells connected to ground-level road through smooth height steps: bridges
    //    stay, roofs and wall tops (behind a height jump) go.
    std::vector<uint8_t> road(static_cast<size_t>(N) * N, 0);
    {
        std::deque<int> q;
        for (int k = 0; k < N * N; ++k)
            if (cls[k] > 0.0f && grounded[k]) { road[k] = 1; q.push_back(k); }
        const float maxStep = cell * 0.3f + 0.15f;
        while (!q.empty())
        {
            const int k = q.front(); q.pop_front();
            const int i = k % N, j = k / N;
            for (int dj = -1; dj <= 1; ++dj)
                for (int di = -1; di <= 1; ++di)
                {
                    const int ni = i + di, nj = j + dj;
                    if ((di == 0 && dj == 0) || ni < 0 || nj < 0 || ni >= N || nj >= N) continue;
                    const int nk = idx(ni, nj);
                    if (road[nk] || cls[nk] <= 0.0f || std::fabs(h[nk] - h[k]) > maxStep) continue;
                    road[nk] = 1;
                    q.push_back(nk);
                }
        }
    }

    // 3. Close one-cell holes (road markings, small decals with other ground models), then
    //    drop specks.
    auto count8 = [&](const std::vector<uint8_t>& m, int i, int j) {
        int c = 0;
        for (int dj = -1; dj <= 1; ++dj)
            for (int di = -1; di <= 1; ++di)
            {
                if (di == 0 && dj == 0) continue;
                const int ni = i + di, nj = j + dj;
                if (ni >= 0 && nj >= 0 && ni < N && nj < N && m[idx(ni, nj)]) ++c;
            }
        return c;
    };
    {
        std::vector<uint8_t> m2 = road;
        for (int j = 1; j < N - 1; ++j)
            for (int i = 1; i < N - 1; ++i)
                if (!road[idx(i, j)] && count8(road, i, j) >= 5)
                {
                    m2[idx(i, j)] = 1;
                    float sum = 0.0f; int c = 0;
                    for (int dj = -1; dj <= 1; ++dj)
                        for (int di = -1; di <= 1; ++di)
                            if (road[idx(i + di, j + dj)]) { sum += h[idx(i + di, j + dj)]; ++c; }
                    h[idx(i, j)] = sum / static_cast<float>(std::max(1, c));
                    cls[idx(i, j)] = 1.0f;
                }
        road.swap(m2);
        std::vector<int> comp(static_cast<size_t>(N) * N, -1);
        for (int k = 0; k < N * N; ++k)
        {
            if (!road[k] || comp[k] >= 0) continue;
            std::vector<int> cells{k};
            comp[k] = k;
            for (size_t t = 0; t < cells.size(); ++t)
            {
                const int c = cells[t], i = c % N, j = c / N;
                const int nb[4] = {i > 0 ? c - 1 : -1, i < N - 1 ? c + 1 : -1, j > 0 ? c - N : -1, j < N - 1 ? c + N : -1};
                for (int nk : nb)
                    if (nk >= 0 && road[nk] && comp[nk] < 0) { comp[nk] = k; cells.push_back(nk); }
            }
            if (static_cast<float>(cells.size()) * cell * cell < 400.0f)   // < 400 m2: a car park patch, not a road
                for (int c : cells) road[c] = 0;
        }
    }

    // 4. Distance to the road edge (chamfer 3-4), for the width estimate.
    std::vector<int> dist(static_cast<size_t>(N) * N, 0);
    for (int k = 0; k < N * N; ++k) dist[k] = road[k] ? 1 << 20 : 0;
    for (int j = 0; j < N; ++j)
        for (int i = 0; i < N; ++i)
        {
            int& d = dist[idx(i, j)];
            if (!d) continue;
            if (i == 0 || j == 0) { d = 3; continue; }
            d = std::min({d, dist[idx(i - 1, j)] + 3, dist[idx(i, j - 1)] + 3, dist[idx(i - 1, j - 1)] + 4,
                          i < N - 1 ? dist[idx(i + 1, j - 1)] + 4 : 3});
        }
    for (int j = N - 1; j >= 0; --j)
        for (int i = N - 1; i >= 0; --i)
        {
            int& d = dist[idx(i, j)];
            if (!d) continue;
            if (i == N - 1 || j == N - 1) { d = 3; continue; }
            d = std::min({d, dist[idx(i + 1, j)] + 3, dist[idx(i, j + 1)] + 3, dist[idx(i + 1, j + 1)] + 4,
                          i > 0 ? dist[idx(i - 1, j + 1)] + 4 : 3});
        }

    // 4b. Reject wide concrete plazas / parking aprons (half-width > 9m -> width > 18m)
    //     so AUTO traffic stays on actual roads instead of wandering across parking lots & slabs.
    {
        const int plazaThresh = static_cast<int>(std::ceil((9.0f / cell) * 3.0f));
        for (int k = 0; k < N * N; ++k)
            if (dist[k] > plazaThresh)
                road[k] = 0;
    }

    // 5. Zhang-Suen thinning to one-cell centre lines.
    std::vector<uint8_t> sk = road;
    for (int j = 0; j < N; ++j) { sk[idx(0, j)] = 0; sk[idx(N - 1, j)] = 0; }
    for (int i = 0; i < N; ++i) { sk[idx(i, 0)] = 0; sk[idx(i, N - 1)] = 0; }
    {
        std::vector<int> del;
        bool changed = true;
        int guard = 0;
        while (changed && guard++ < 200)
        {
            changed = false;
            for (int pass = 0; pass < 2; ++pass)
            {
                del.clear();
                for (int j = 1; j < N - 1; ++j)
                    for (int i = 1; i < N - 1; ++i)
                    {
                        if (!sk[idx(i, j)]) continue;
                        const int p2 = sk[idx(i, j - 1)], p3 = sk[idx(i + 1, j - 1)], p4 = sk[idx(i + 1, j)], p5 = sk[idx(i + 1, j + 1)];
                        const int p6 = sk[idx(i, j + 1)], p7 = sk[idx(i - 1, j + 1)], p8 = sk[idx(i - 1, j)], p9 = sk[idx(i - 1, j - 1)];
                        const int B = p2 + p3 + p4 + p5 + p6 + p7 + p8 + p9;
                        if (B < 2 || B > 6) continue;
                        const int seq[9] = {p2, p3, p4, p5, p6, p7, p8, p9, p2};
                        int A = 0;
                        for (int t = 0; t < 8; ++t) if (!seq[t] && seq[t + 1]) ++A;
                        if (A != 1) continue;
                        if (pass == 0 ? (p2 * p4 * p6 != 0 || p4 * p6 * p8 != 0) : (p2 * p4 * p8 != 0 || p2 * p6 * p8 != 0)) continue;
                        del.push_back(idx(i, j));
                    }
                for (int k : del) sk[k] = 0;
                if (!del.empty()) changed = true;
            }
        }
    }

    // 6. Nodes: skeleton cells with 1 or >= 3 neighbours; touching junction cells merge.
    std::vector<int> nodeOf(static_cast<size_t>(N) * N, -1);
    std::vector<Vector3> nodePos;
    std::vector<int> nodeCnt;
    for (int k = 0; k < N * N; ++k)
    {
        if (!sk[k] || nodeOf[k] >= 0) continue;
        const int nb = count8(sk, k % N, k / N);
        if (nb == 2) continue;
        const int id = static_cast<int>(nodePos.size());
        nodePos.push_back(Vector3::ZERO);
        nodeCnt.push_back(0);
        std::vector<int> st{k};
        nodeOf[k] = id;
        while (!st.empty())
        {
            const int c = st.back(); st.pop_back();
            nodePos[id] += Vector3(wx(c % N), h[c], wz(c / N));
            ++nodeCnt[id];
            if (count8(sk, c % N, c / N) < 3) continue;   // only junction cells spread the cluster
            for (int dj = -1; dj <= 1; ++dj)
                for (int di = -1; di <= 1; ++di)
                {
                    const int ni = c % N + di, nj = c / N + dj;
                    if (ni < 0 || nj < 0 || ni >= N || nj >= N) continue;
                    const int nk = idx(ni, nj);
                    if (sk[nk] && nodeOf[nk] < 0 && count8(sk, ni, nj) >= 3) { nodeOf[nk] = id; st.push_back(nk); }
                }
        }
    }
    for (size_t n = 0; n < nodePos.size(); ++n)
        nodePos[n] /= static_cast<float>(std::max(1, nodeCnt[n]));

    // 7. Trace the chains between nodes (and pure loops).
    std::vector<uint8_t> used(static_cast<size_t>(N) * N, 0);
    struct Chain { std::vector<int> cells; int a, b; };
    std::vector<Chain> chains;
    auto walk = [&](int startNodeCell, int first) {
        Chain ch;
        ch.a = nodeOf[startNodeCell];
        ch.b = -1;
        ch.cells.push_back(startNodeCell);
        int prev = startNodeCell, cur = first;
        while (true)
        {
            ch.cells.push_back(cur);
            if (nodeOf[cur] >= 0) { ch.b = nodeOf[cur]; break; }
            used[cur] = 1;
            int next = -1;
            for (int dj = -1; dj <= 1 && next < 0; ++dj)
                for (int di = -1; di <= 1; ++di)
                {
                    const int ni = cur % N + di, nj = cur / N + dj;
                    if ((di == 0 && dj == 0) || ni < 0 || nj < 0 || ni >= N || nj >= N) continue;
                    const int nk = idx(ni, nj);
                    if (!sk[nk] || nk == prev || (used[nk] && nodeOf[nk] < 0)) continue;
                    if (nodeOf[nk] >= 0 && nodeOf[nk] == ch.a && ch.cells.size() < 3) continue;
                    next = nk;
                    break;
                }
            if (next < 0) break;
            prev = cur;
            cur = next;
            if (ch.cells.size() > static_cast<size_t>(N) * 8) break;
        }
        return ch;
    };
    for (int k = 0; k < N * N; ++k)
    {
        if (!sk[k] || nodeOf[k] < 0) continue;
        for (int dj = -1; dj <= 1; ++dj)
            for (int di = -1; di <= 1; ++di)
            {
                const int ni = k % N + di, nj = k / N + dj;
                if ((di == 0 && dj == 0) || ni < 0 || nj < 0 || ni >= N || nj >= N) continue;
                const int nk = idx(ni, nj);
                if (!sk[nk] || used[nk] || nodeOf[nk] >= 0) continue;
                Chain ch = walk(k, nk);
                if (ch.b < 0) ch.b = ch.a;
                chains.push_back(std::move(ch));
            }
    }
    for (int k = 0; k < N * N; ++k)     // closed loops with no node at all
    {
        if (!sk[k] || used[k] || nodeOf[k] >= 0) continue;
        const int id = static_cast<int>(nodePos.size());
        nodePos.push_back(Vector3(wx(k % N), h[k], wz(k / N)));
        nodeOf[k] = id;
        int first = -1;
        for (int dj = -1; dj <= 1 && first < 0; ++dj)
            for (int di = -1; di <= 1; ++di)
            {
                const int ni = k % N + di, nj = k / N + dj;
                if ((di == 0 && dj == 0) || ni < 0 || nj < 0 || ni >= N || nj >= N) continue;
                if (sk[idx(ni, nj)] && !used[idx(ni, nj)]) { first = idx(ni, nj); break; }
            }
        if (first < 0) continue;
        Chain ch = walk(k, first);
        ch.b = id;
        chains.push_back(std::move(ch));
    }

    // 8. Chains -> smooth polylines. Short dead-end spurs (thinning artefacts) are dropped.
    std::vector<int> degree(nodePos.size(), 0);
    for (const auto& ch : chains) { ++degree[ch.a]; ++degree[ch.b]; }
    for (const auto& ch : chains)
    {
        const float len = static_cast<float>(ch.cells.size()) * cell;
        const bool deadEnd = degree[ch.a] == 1 || degree[ch.b] == 1;
        if (len < (deadEnd ? 30.0f : 9.0f))
            continue;
        std::vector<Vector3> raw;
        std::vector<float> widths;
        float kindSum = 0.0f;
        raw.push_back(nodePos[ch.a]);
        for (size_t t = 1; t + 1 < ch.cells.size(); ++t)
        {
            const int c = ch.cells[t];
            raw.push_back(Vector3(wx(c % N), h[c], wz(c / N)));
            widths.push_back(static_cast<float>(dist[c]) / 3.0f * cell * 2.0f);
            kindSum += cls[c];
        }
        raw.push_back(nodePos[ch.b]);
        // Moving average keeps the ends on their nodes; pull back any smoothed point that leaves road cells
        // so sharp mountain hairpins never cut across hillsides or ditches.
        std::vector<Vector3> sm = raw;
        for (int it = 0; it < 5; ++it)
        {
            std::vector<Vector3> nx = sm;
            for (size_t t = 1; t + 1 < sm.size(); ++t)
            {
                Vector3 cand = (sm[t - 1] + sm[t] * 2.0f + sm[t + 1]) * 0.25f;
                const int ci = static_cast<int>(std::floor((cand.x - x0) / cell));
                const int cj = static_cast<int>(std::floor((cand.z - z0) / cell));
                if (ci >= 0 && cj >= 0 && ci < N && cj < N && road[idx(ci, cj)])
                    nx[t] = cand;
                else
                    nx[t] = (sm[t] + raw[t]) * 0.5f;
            }
            sm.swap(nx);
        }
        // Resample ~4 m.
        TrafficRoad rd;
        rd.nodeA = ch.a;
        rd.nodeB = ch.b;
        rd.points.push_back(sm.front());
        float acc = 0.0f;
        for (size_t t = 1; t < sm.size(); ++t)
        {
            Vector3 a = sm[t - 1];
            const Vector3 b = sm[t];
            float seg = a.distance(b);
            while (acc + seg >= 4.0f)
            {
                const float f = (4.0f - acc) / std::max(seg, 1e-4f);
                a = a + (b - a) * f;
                rd.points.push_back(a);
                seg = a.distance(b);
                acc = 0.0f;
            }
            acc += seg;
        }
        if (rd.points.back().distance(sm.back()) > 1.0f)
            rd.points.push_back(sm.back());
        else
            rd.points.back() = sm.back();
        if (rd.points.size() < 2)
            continue;
        for (auto& p : rd.points)
            p.y = GetSurfaceHeightAt(p.x, p.z, p.y + 1.5f);
        if (!widths.empty())
        {
            std::nth_element(widths.begin(), widths.begin() + widths.size() / 2, widths.end());
            const float medW = widths[widths.size() / 2];
            if (medW > 20.0f)
                continue;
            rd.width = std::clamp(medW, 3.0f, 18.0f);
        }
        rd.kind = widths.empty() ? 1.0f : kindSum / static_cast<float>(widths.size());
        roads.push_back(std::move(rd));
    }
    return roads;
}
