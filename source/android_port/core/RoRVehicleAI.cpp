/*
    This source file is part of Rixof (Rigs of Rods Godot port).

    Controls and senses for the player's own cars when the game drives them (follow, chase, flee,
    steering behind a tow rope). The decisions are made in godot_project/scripts/main/VehicleAI.gd.
*/

#include "RoRWorld.h"
#include "RoRActor.h"

#include <algorithm>
#include <cmath>

using namespace Ogre;
using namespace RoR;

static Actor* own_car(Actor* a)
{
    return a && !a->m_traffic && a->ar_state == ActorState::LOCAL_SIMULATED ? a : nullptr;
}

bool RoRWorld::AiTake(int actorIdx, bool engine)
{
    Actor* a = own_car(GetActorAt(actorIdx));
    if (!a) return false;
    a->SetParkingBrake(false);
    if (a->ar_engine && engine)
    {
        a->ar_engine->setAutoMode(SimGearboxMode::AUTO);
        if (!a->IsEngineRunning()) a->SetEngineRunning(true);
    }
    return true;
}

void RoRWorld::AiPark(int actorIdx)
{
    if (Actor* a = own_car(GetActorAt(actorIdx))) a->SetParkingBrake(true);
}

// gear: -1 reverse, 0 neutral, 1 drive
void RoRWorld::AiDrive(int actorIdx, float throttle, float brake, float steer, int gear)
{
    Actor* a = own_car(GetActorAt(actorIdx));
    if (!a) return;
    if (a->ar_engine && a->ar_engine->getAutoMode() == SimGearboxMode::AUTO)
    {
        const int want = gear < 0 ? Engine::REAR : gear == 0 ? Engine::NEUTRAL : Engine::DRIVE;
        if (static_cast<int>(a->ar_engine->getAutoShift()) != want) a->ar_engine->autoShiftSet(want);
    }
    a->SetThrottle(throttle);
    a->SetBrake(brake);
    a->SetSteering(steer, SteerInput::Analog);
}

RoRWorld::AiSense RoRWorld::GetAiSense(int actorIdx) const
{
    AiSense s;
    const Actor* a = GetActorAt(actorIdx);
    if (!a || a->ar_num_nodes <= 0) return s;
    s.up = a->GetUp().normalisedCopy();
    s.dir = a->GetDirection().normalisedCopy();
    const Vector3 right = s.dir.crossProduct(s.up).normalisedCopy();

    Vector3 com = Vector3::ZERO;
    float mass = 0.0f;
    for (int i = 0; i < a->ar_num_nodes; ++i)
    {
        const auto& n = a->ar_nodes[i];
        com += n.AbsPosition * n.mass;
        s.vel += n.Velocity * n.mass;
        mass += n.mass;
    }
    if (mass <= 0.0f) return s;
    com /= mass;
    s.vel /= mass;

    // Axles: the foremost wheels steer, the mean of the wheels of the rear half is what the car turns about.
    float lo = 1e9f, hi = -1e9f, bottom = 1e9f;
    int wheels = 0;
    const auto along = [&](const wheel_t& w) {
        return (0.5f * (w.wh_axis_node_0->AbsPosition + w.wh_axis_node_1->AbsPosition) - com).dotProduct(s.dir);
    };
    const auto usable = [](const wheel_t& w) { return !w.wh_is_detached && w.wh_axis_node_0 && w.wh_axis_node_1; };
    for (int i = 0; i < a->ar_num_wheels; ++i)
    {
        const auto& w = a->ar_wheels[i];
        if (!usable(w)) continue;
        const Vector3 c = 0.5f * (w.wh_axis_node_0->AbsPosition + w.wh_axis_node_1->AbsPosition) - com;
        lo = std::min(lo, along(w));
        hi = std::max(hi, along(w));
        s.half_track = std::max(s.half_track, std::fabs(c.dotProduct(right)));
        bottom = std::min(bottom, c.dotProduct(s.up) - w.wh_radius);
        ++wheels;
    }
    s.front = com + s.dir * 1.3f;
    s.rear = com - s.dir * 1.3f;
    if (wheels >= 2 && hi - lo > 0.5f)
    {
        float sums[2] = {0.0f, 0.0f};
        int counts[2] = {0, 0};
        for (int i = 0; i < a->ar_num_wheels; ++i)
        {
            const auto& w = a->ar_wheels[i];
            if (!usable(w)) continue;
            const float at = along(w);
            if (at > hi - 0.6f) { sums[0] += at; ++counts[0]; }
            else if (at < 0.5f * (lo + hi)) { sums[1] += at; ++counts[1]; }
        }
        if (counts[0] && counts[1])
        {
            s.front = com + s.dir * (sums[0] / counts[0]);
            s.rear = com + s.dir * (sums[1] / counts[1]);
        }
        s.cog_height = std::max(0.2f, -bottom);
    }
    for (int i = 0; i < a->ar_num_nodes; ++i)
    {
        const float at = (a->ar_nodes[i].AbsPosition - s.rear).dotProduct(s.dir);
        s.nose = std::max(s.nose, at);
        s.tail = std::max(s.tail, -at);
    }
    s.steer = a->ar_hydro_dir_state;
    s.throttle = a->m_user_throttle;
    s.wheels = wheels;
    if (a->ar_engine)
    {
        s.has_engine = true;
        s.engine_on = a->ar_engine->isRunning();
        s.gear = a->ar_engine->getGear();
        s.rpm = a->ar_engine->getRPM();
    }
    s.valid = true;
    return s;
}

// Drives an imaginary car of this width along each heading and returns, per heading, how far it gets (m)
// and how much of that is road (0..1). ignoreIdx: a vehicle that is no obstacle (-1 none).
std::vector<float> RoRWorld::AiProbe(int actorIdx, const std::vector<float>& headings, float distance, int ignoreIdx) const
{
    std::vector<float> out(headings.size() * 2, 0.0f);
    const Actor* a = GetActorAt(actorIdx);
    const AiSense s = GetAiSense(actorIdx);
    if (!a || !s.valid || !m_collisions) return out;
    constexpr float STEP = 1.5f, EYE = 0.75f;
    const int steps = std::clamp(static_cast<int>(distance / STEP), 1, 60);
    const float half = s.half_track + 0.35f;

    std::vector<const AxisAlignedBox*> others;
    std::vector<int> mine;
    mine.push_back(actorIdx);
    for (size_t k = 0; k < mine.size() && k < 8; ++k)
        for (const auto& l : m_coupler_locks)
            if (l.locked && (l.actorA == mine[k] || l.actorB == mine[k]))
            {
                const int o = l.actorA == mine[k] ? l.actorB : l.actorA;
                if (std::find(mine.begin(), mine.end(), o) == mine.end()) mine.push_back(o);
            }
    for (int i = 0; i < static_cast<int>(m_actors.size()); ++i)
        if (m_actors[i] && i != ignoreIdx && !m_actors[i]->m_traffic_ghost && std::find(mine.begin(), mine.end(), i) == mine.end())
            others.push_back(&m_actors[i]->ar_bounding_box);

    for (size_t h = 0; h < headings.size(); ++h)
    {
        const float yaw = std::atan2(s.dir.x, s.dir.z) - headings[h];   // positive heading = to the right
        const Vector3 fwd(std::sin(yaw), 0.0f, std::cos(yaw));
        const Vector3 side(-fwd.z, 0.0f, fwd.x);
        float clear = 0.0f, road = 0.0f;
        Vector3 prev[2];
        for (int k = 0; k < 2; ++k)
        {
            prev[k] = s.front + side * (k ? half : -half);
            prev[k].y = m_collisions->getSurfaceHeightAt(prev[k].x, prev[k].z, s.front.y + 0.5f);
        }
        bool blocked = false;
        int done = 0;
        for (; done < steps && !blocked; ++done)
        {
            for (int k = 0; k < 2 && !blocked; ++k)
            {
                Vector3 p = prev[k] + fwd * STEP;
                p.y = m_collisions->getSurfaceHeightAt(p.x, p.z, prev[k].y + 1.3f);
                const float rise = p.y - prev[k].y;
                blocked = rise > 0.7f * STEP || rise < -0.8f * STEP || (m_has_water && p.y < m_water_line - 0.35f) ||
                          p.x < 1.0f || p.z < 1.0f;
                if (!blocked)
                {
                    const Vector3 from = prev[k] + Vector3::UNIT_Y * EYE;
                    const Vector3 leg = p - prev[k];
                    float dist = 0.0f;
                    Vector3 normal;
                    ground_model_t* gm = nullptr;
                    blocked = m_collisions->raycastDown(from, leg.normalisedCopy(), leg.length(), dist, normal, gm) && std::fabs(normal.y) < 0.6f;
                }
                for (const auto* box : others)
                    if (p.x > box->getMinimum().x - 0.4f && p.x < box->getMaximum().x + 0.4f && p.z > box->getMinimum().z - 0.4f &&
                        p.z < box->getMaximum().z + 0.4f && p.y + 2.5f > box->getMinimum().y && p.y < box->getMaximum().y)
                        blocked = true;
                prev[k] = p;
            }
            if (blocked) break;
            clear += STEP;
            const Vector3 mid = 0.5f * (prev[0] + prev[1]);
            const ground_model_t* gm = m_collisions->resolveTerrainGroundModel(mid.x, mid.z);
            std::string n(gm ? gm->name : "");
            for (auto& c : n) c = static_cast<char>(std::tolower(static_cast<unsigned char>(c)));
            for (const char* w : {"asphalt", "concrete", "road", "tarmac", "gravel", "cobble", "track"})
                if (n.find(w) != std::string::npos) { road += 1.0f; break; }
        }
        out[2 * h] = clear;
        out[2 * h + 1] = done > 0 ? road / static_cast<float>(done) : 0.0f;
    }
    return out;
}
