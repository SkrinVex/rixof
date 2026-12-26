// SPDX-License-Identifier: GPL-3.0-or-later
#include "BodyDirt.h"
#include "Collisions.h"
#include <algorithm>
#include <atomic>
#include <cmath>
#include <cstring>

namespace RoR {
using Ogre::Vector3;

namespace {
bool Counts(const node_t& n) { return !n.nd_tyre_node && !n.nd_rim_node && !n.nd_cinecam_node; }
}

bool BodyDirt::PoseOf(const Actor& a, Pose& out)
{
    const auto& rest = a.ar_initial_node_positions;
    const int count = a.ar_num_nodes;
    if (count < 8 || static_cast<int>(rest.size()) < count)
        return false;
    // Split the body into front and rear, left and right as it was built, and join the middles of the halves.
    Vector3 mid(0, 0, 0), dir = a.ar_dirt_axis;
    int n = 0;
    for (int i = 0; i < count; ++i)
        if (Counts(a.ar_nodes[i])) { mid += rest[i]; ++n; }
    if (n < 8) return false;
    mid /= static_cast<float>(n);
    const Vector3 across(-dir.z, 0.f, dir.x);
    Vector3 half[4];
    int in[4] = { 0, 0, 0, 0 };
    out.center = out.velocity = Vector3(0, 0, 0);
    for (int i = 0; i < count; ++i)
    {
        const node_t& node = a.ar_nodes[i];
        if (!Counts(node)) continue;
        const Vector3 r = rest[i] - mid;
        const int f = r.dotProduct(dir) >= 0.f ? 0 : 1, s = r.dotProduct(across) >= 0.f ? 2 : 3;
        half[f] += node.AbsPosition; ++in[f];
        half[s] += node.AbsPosition; ++in[s];
        out.center += node.AbsPosition;
        out.velocity += node.Velocity;
    }
    if (!in[0] || !in[1] || !in[2] || !in[3]) return false;
    out.center /= static_cast<float>(n);
    out.velocity /= static_cast<float>(n);
    out.along = half[0] / static_cast<float>(in[0]) - half[1] / static_cast<float>(in[1]);
    out.side = half[2] / static_cast<float>(in[2]) - half[3] / static_cast<float>(in[3]);
    if (out.along.normalise() < 0.05f || out.side.normalise() < 0.02f) return false;
    out.up = out.side.crossProduct(out.along);
    if (out.up.normalise() < 0.1f) return false;
    out.side = out.along.crossProduct(out.up);
    return std::isfinite(out.center.x + out.along.x + out.up.x);
}

/// The same frame in the rest positions: of the rest pose itself, not of the bent body.
bool BodyDirt::RestPose(const Actor& a, Pose& at)
{
    const auto& rest = a.ar_initial_node_positions;
    if (a.ar_num_nodes < 8 || static_cast<int>(rest.size()) < a.ar_num_nodes) return false;
    Vector3 mid(0, 0, 0), part[4];
    int n = 0, in[4] = { 0, 0, 0, 0 };
    const Vector3 dir = a.ar_dirt_axis, across(-dir.z, 0.f, dir.x);
    for (int i = 0; i < a.ar_num_nodes; ++i) if (Counts(a.ar_nodes[i])) { mid += rest[i]; ++n; }
    if (n < 8) return false;
    mid /= static_cast<float>(n);
    for (int i = 0; i < a.ar_num_nodes; ++i)
    {
        if (!Counts(a.ar_nodes[i])) continue;
        const Vector3 r = rest[i] - mid;
        const int f = r.dotProduct(dir) >= 0.f ? 0 : 1, s = r.dotProduct(across) >= 0.f ? 2 : 3;
        part[f] += rest[i]; ++in[f];
        part[s] += rest[i]; ++in[s];
    }
    at.center = mid;
    at.velocity = Vector3(0, 0, 0);
    at.along = (part[0] / static_cast<float>(std::max(1, in[0])) - part[1] / static_cast<float>(std::max(1, in[1]))).normalisedCopy();
    at.side = (part[2] / static_cast<float>(std::max(1, in[2])) - part[3] / static_cast<float>(std::max(1, in[3]))).normalisedCopy();
    at.up = at.side.crossProduct(at.along).normalisedCopy();
    at.side = at.along.crossProduct(at.up);
    return true;
}

BodyDirt::BodyDirt(const Actor& a)
{
    m_wheels.assign(static_cast<size_t>(std::max(0, a.ar_num_wheels)) * 2, 0.f);
    m_splash.assign(static_cast<size_t>(std::max(0, a.ar_num_wheels)), {});
    // The box around everything as it was built, in the pose it had then.
    const auto& rest = a.ar_initial_node_positions;
    Vector3 lo(1e9f, 1e9f, 1e9f), hi(-1e9f, -1e9f, -1e9f);
    Pose p, at;
    if (!PoseOf(a, p) || !RestPose(a, at)) return;
    for (int i = 0; i < a.ar_num_nodes; ++i)
    {
        if (a.ar_nodes[i].nd_cinecam_node) continue;
        const Vector3 q = at.ToLocal(rest[i]);
        lo.x = std::min(lo.x, q.x); lo.y = std::min(lo.y, q.y); lo.z = std::min(lo.z, q.z);
        hi.x = std::max(hi.x, q.x); hi.y = std::max(hi.y, q.y); hi.z = std::max(hi.z, q.z);
    }
    const Vector3 pad(0.25f, 0.2f, 0.25f), size = hi - lo + pad * 2.f;
    m_cell = std::max({ 0.2f, size.x / 40.f, size.y / 18.f, size.z / 18.f });
    m_nx = std::max(2, static_cast<int>(std::ceil(size.x / m_cell)));
    m_ny = std::max(2, static_cast<int>(std::ceil(size.y / m_cell)));
    m_nz = std::max(2, static_cast<int>(std::ceil(size.z / m_cell)));
    m_lo = (lo + hi) * 0.5f - Vector3(m_nx, m_ny, m_nz) * (0.5f * m_cell);
    m_mud.assign(static_cast<size_t>(m_nx) * m_ny * m_nz, 0.f);
    // The top of the body over every column, from the nodes around it.
    m_open.assign(m_mud.size(), 0);
    std::vector<Vector3> at_rest;
    for (int i = 0; i < a.ar_num_nodes; ++i) if (Counts(a.ar_nodes[i])) at_rest.push_back(at.ToLocal(rest[i]) - m_lo);
    for (int k = 0; k < m_nz; ++k)
        for (int i = 0; i < m_nx; ++i)
        {
            const float x = (i + 0.5f) * m_cell, z = (k + 0.5f) * m_cell;
            float top = -1.f, reach = 1e9f;
            for (const Vector3& q : at_rest)
            {
                const float d = std::hypot(q.x - x, q.z - z);
                reach = std::min(reach, d);
                if (d < 0.55f) top = std::max(top, q.y);
            }
            const float edge = std::min(z, m_nz * m_cell - z) - pad.z;      // m to the side of the body
            const float skin = std::clamp(1.f - edge / 0.35f, 0.f, 1.f);
            for (int j = 0; j < m_ny; ++j)
            {
                const float y = (j + 0.5f) * m_cell, under = top < 0.f ? 0.f : top - y;
                const float high = std::clamp((y - 0.35f) / 0.35f, 0.f, 1.f);       // sills and arches stay dirty the longest
                const float open = std::max(std::exp(-std::max(0.f, under - 0.12f) / 0.22f), skin * (0.10f + 0.32f * high));
                m_open[(static_cast<size_t>(k) * m_ny + j) * m_nx + i] = static_cast<uint8_t>(std::clamp(std::max(open, 0.02f), 0.f, 1.f) * 255.f);
            }
        }
    m_snow.assign(m_mud.size(), 0.f);
    m_wet.assign(m_mud.size(), 0.f);
}

BodyDirt::Splash BodyDirt::SplashOf(const Actor& a, int wheel, const Surroundings& around)
{
    const wheel_t& w = a.ar_wheels[wheel];
    if (w.wh_is_detached || !w.wh_axis_node_0 || !w.wh_axis_node_1 || !around.ground) return {};
    const Vector3 vel = (w.wh_axis_node_0->Velocity + w.wh_axis_node_1->Velocity) * 0.5f;
    const float pace = std::hypot(vel.x, vel.z), spin = std::fabs(w.wh_speed) - pace;
    if (pace < 0.9f && spin < 2.f) return {};
    const Vector3 hub = (w.wh_axis_node_0->AbsPosition + w.wh_axis_node_1->AbsPosition) * 0.5f;
    const float r = std::max(w.wh_radius, 0.12f), bottom = hub.y - r;
    const Collisions& c = *around.ground;
    Splash s;
    if (const float deep = c.poolOver(hub.x, hub.z, bottom); deep > 0.01f && deep < 2.f * r)
        s = { std::clamp(deep / 0.10f, 0.3f, 1.f), 1.f };
    if (!around.winter && c.weather().puddles > 0.f && s.water < 1.f)
    {
        // The same water as under the wheels in TireEffects.gd
        const ground_model_t* gm = nullptr;
        for (int j = 0; j < w.wh_num_nodes; ++j)
        {
            const node_t* n = w.wh_nodes[j];
            if (!n || !n->nd_last_collision_gm || !(n->nd_has_ground_contact || n->nd_has_mesh_contact)) continue;
            if (!gm || n->nd_last_collision_gm->fx_type == Collisions::FX_HARD) gm = n->nd_last_collision_gm;
        }
        if (gm && gm != &a.ar_submesh_ground_model)
        {
            const bool soft = gm->fx_type != Collisions::FX_HARD;
            const float water = c.weather().puddle(hub.x, hub.z, soft) * (std::strstr(gm->name, "grass") ? 0.4f : 1.f);
            if (water > s.water) s = { water, soft ? 0.8f : 0.12f };
        }
    }
    if (around.water && around.waterLine < hub.y + r)
        if (const float water = std::min(1.f, (around.waterLine - bottom) / 0.15f); water > s.water) s = { water, 0.f };
    if (s.water < 0.03f) return {};
    const float force = std::max(std::pow(std::clamp((pace - 0.8f) / 14.f, 0.f, 1.f), 0.8f), 0.5f * std::clamp(spin / 12.f, 0.f, 1.f));
    s.water *= force;
    return s;
}

bool BodyDirt::Splashes(const Actor& a, const Surroundings& around)
{
    for (int i = 0; i < a.ar_num_wheels; ++i) if (SplashOf(a, i, around).water > 0.02f) return true;
    return false;
}

void BodyDirt::Wade(const Actor& a, const Surroundings& around, float dt)
{
    for (int i = 0; i < a.ar_num_wheels && i < static_cast<int>(m_splash.size()); ++i)
    {
        const Splash s = SplashOf(a, i, around);
        m_splash[i].water += s.water * dt;
        m_splash[i].silt += s.water * s.silt * dt;
        m_any |= s.water > 0.f;
    }
}

void BodyDirt::Step(const Actor& a, const Surroundings& around, float dt)
{
    Pose pose;
    if (m_mud.empty() || !around.ground || !PoseOf(a, pose)) return;
    dt = std::min(dt, 0.25f);
    const Collisions& c = *around.ground;
    const SnowField& snow = c.snowField();
    const float speed = pose.velocity.length();
    const Vector3 lead = speed > 0.5f ? pose.velocity * (0.30f / speed) : Vector3(0, 0, 0);

    const bool reversing = a.ar_engine && a.ar_engine->getGear() < 0;

    // Wheels: what they throw up, and how dirty they are themselves.
    struct Spray { Vector3 hub, way; float mud, snow; bool wave; float water = 0.f, silt = 0.f; };
    std::vector<Spray> sprays;
    const std::vector<Splash> splashed(m_splash);
    std::fill(m_splash.begin(), m_splash.end(), Splash{});
    float snowTopNear = -1e9f;
    for (int i = 0; i < a.ar_num_wheels && 2 * i + 1 < static_cast<int>(m_wheels.size()); ++i)
    {
        const wheel_t& w = a.ar_wheels[i];
        if (w.wh_is_detached || !w.wh_axis_node_0 || !w.wh_axis_node_1) continue;
        const Vector3 hub = (w.wh_axis_node_0->AbsPosition + w.wh_axis_node_1->AbsPosition) * 0.5f;
        const Vector3 vel = (w.wh_axis_node_0->Velocity + w.wh_axis_node_1->Velocity) * 0.5f;
        const float r = std::max(w.wh_radius, 0.12f);
        const float tread = std::fabs(w.wh_speed);
        float inSnow = 0.f;
        if (snow.active())
        {
            // Its own rut is packed: look beside it, at the drift it goes through.
            const Vector3 axle = (w.wh_axis_node_1->AbsPosition - w.wh_axis_node_0->AbsPosition).normalisedCopy() * 0.35f;
            for (const Vector3& at : { hub + lead * 1.5f, hub + axle, hub - axle })
            {
                const float top = c.terrainHeight(at.x, at.z) + snow.fresh(at.x, at.z) * snow.left(at.x, at.z);
                snowTopNear = std::max(snowTopNear, top);
                inSnow = std::max(inSnow, std::min(top - (hub.y - r), snow.fresh(at.x, at.z)));
            }
        }
        float& mud = m_wheels[2 * i];
        float& white = m_wheels[2 * i + 1];
        const float muddy = std::clamp(w.wh_mud / 0.12f, 0.f, 1.f), snowy = std::clamp((inSnow - 0.03f) / 0.12f, 0.f, 1.f);
        if (muddy > 0.f) mud = std::min(1.f, mud + 1.4f * muddy * (0.2f + std::min(tread, 4.f) * 0.25f) * dt);
        else if (mud > 0.3f) mud = std::max(0.3f, mud - 0.012f * tread * dt);           // flies off, the rest dries on
        if (snowy > 0.f) white = std::min(1.f, white + 1.2f * snowy * (0.2f + std::min(tread, 4.f) * 0.25f) * dt);
        else white = std::max(0.f, white - (0.01f + 0.015f * tread) * dt);
        if (!around.winter) white = std::max(0.f, white - 0.4f * dt);
        if (around.water && hub.y - r * 0.6f < around.waterLine)
        {
            mud = std::max(0.f, mud - (0.25f + 0.25f * std::min(tread, 6.f)) * dt);
            white = std::max(0.f, white - 2.f * dt);
        }
        if (around.wash > 0.f) { mud = std::max(0.f, mud - 0.28f * around.wash * dt); white = std::max(0.f, white - 0.8f * around.wash * dt); }
        if (around.wetRoad > 0.f && muddy <= 0.f) mud = std::max(0.f, mud - (0.002f + 0.0025f * std::min(tread, 16.f)) * around.wetRoad * dt);
        const float pace = std::max(tread, std::hypot(vel.x, vel.z));
        if (const Splash& s = splashed[i]; s.water > 0.f)
        {
            // Water flies further than mud: a sheet up along the side, and the bow wave of the leading wheels that the nose drives into.
            const float water = std::min(1.f, s.water / dt), silt = s.silt / s.water, heading = pose.velocity.dotProduct(pose.along);
            sprays.push_back({ hub - pose.up * (0.5f * r), (pose.up * 0.85f - pose.along * (heading < 0.f ? -0.5f : 0.5f)).normalisedCopy(), 0.f, 0.f, false, water, silt });
            if (heading * pose.ToLocal(hub).x > 0.f)
                sprays.push_back({ hub, pose.along * (heading > 0.f ? 0.85f : -0.85f) + pose.up * 0.52f, 0.f, 0.f, true, water * std::min(1.f, std::fabs(heading) / 9.f), silt });
        }
        if (pace > 1.f && (muddy > 0.f || snowy > 0.f))
        {
            // Up and back from the tread, seen from the moving body.
            Vector3 back = pose.along * (reversing ? 0.75f : -0.75f) + pose.up * 0.65f;
            sprays.push_back({ hub - pose.up * (0.6f * r), back, muddy * std::min(pace / 7.f, 1.6f), snowy * std::min(pace / 9.f, 1.4f), false });
            // The leading wheels push a wave ahead at speed, and the nose drives into it: that is how headlights get dirty.
            const float heading = pose.velocity.dotProduct(pose.along), plunge = std::min((pace - 4.f) / 10.f, 1.f);
            if (plunge > 0.f && heading * pose.ToLocal(hub).x > 0.f)
                sprays.push_back({ hub, pose.along * (heading > 0.f ? 0.93f : -0.93f) + pose.up * 0.37f, 1.1f * muddy * plunge, 1.0f * snowy * plunge, true });
        }
    }

    const bool mudHere = c.isMudSoft();
    const bool under = around.water && a.ar_in_water;
    const float shed = speed > 10.f ? 0.004f * (speed - 10.f) * 0.1f : 0.f;
    bool any = false, wetAny = false, soiled = false;
    // What it was splashed with is dry in some two minutes, sooner in the wind of driving.
    const float dries = around.rain > 0.f ? 0.f : (0.008f + 0.0009f * speed) * dt;
    // A steady rain cleans the roof in some four minutes and the doors in eight, a downpour twice as fast; whoever drives into it meets more of it in front.
    const float wash = around.rain * (0.60f + 0.40f * around.rain) / 110.f;
    const float ahead = std::clamp(pose.velocity.dotProduct(pose.along) / 25.f, 0.f, 1.f) * 0.5f;
    const float settle = around.snowfall * std::clamp(1.f - speed / 9.f, 0.f, 1.f) / 190.f;
    for (int k = 0; k < m_nz; ++k)
        for (int j = 0; j < m_ny; ++j)
            for (int i = 0; i < m_nx; ++i)
            {
                const size_t q = (static_cast<size_t>(k) * m_ny + j) * m_nx + i;
                float& mud = m_mud[q];
                float& white = m_snow[q];
                const Vector3 at = pose.ToWorld(m_lo + Vector3(i + 0.5f, j + 0.5f, k + 0.5f) * m_cell);
                float& wet = m_wet[q];
                float addMud = 0.f, addSnow = 0.f, spatMud = 0.f, spatSnow = 0.f, spatWet = 0.f, spatSilt = 0.f;
                // In it, or about to push into it. What the car shoves along climbs a hand or two above the surface.
                const auto touch = [speed](float over, float reach, float& add, float& spat, float rate) {
                    if (over < 0.03f) add += rate;
                    else if (speed > 0.4f && over < reach) spat = std::max(spat, 0.45f * (1.f - over / reach));
                };
                if (mudHere)
                {
                    float g, f, top, b, over = 1e9f;
                    if (c.mudAt(at.x, at.z, g, f, top, b)) over = at.y - top;
                    if (speed > 0.4f && c.mudAt(at.x + lead.x, at.z + lead.z, g, f, top, b)) over = std::min(over, at.y - top);
                    touch(over, 0.34f, addMud, spatMud, 2.2f);
                }
                if (snow.active() && at.y < snowTopNear + 0.6f)
                {
                    const float x = at.x + lead.x, z = at.z + lead.z;
                    const float deep = snow.fresh(x, z) * snow.left(x, z);
                    if (deep > 0.06f) touch(at.y - c.terrainHeight(x, z) - deep, 0.38f, addSnow, spatSnow, 0.35f + 0.25f * std::min(speed, 8.f));
                }
                for (const Spray& s : sprays)
                {
                    const Vector3 d = at - s.hub;
                    const float dist = d.length();
                    if (dist > 2.6f) continue;
                    const float along = std::max(0.f, d.dotProduct(s.way) / std::max(dist, 0.05f));
                    if (s.water > 0.f)
                    {
                        // The faster, the higher it gets: at walking pace to the sills, at speed over the roof.
                        const float high = std::max(0.f, d.dotProduct(pose.up)) / (0.12f + 0.60f * s.water);
                        const float hit = s.water * std::exp(-0.6f * dist - high) * (s.wave ? along * along * along * along : 0.42f + 0.58f * along * along);
                        spatWet += hit;
                        spatSilt += hit * s.silt;
                        continue;
                    }
                    // The wave is flat: bumper, grille and lamps get it, the bonnet only drops.
                    const float hit = std::exp(-1.25f * dist) * (s.wave ? along * along * along * along * along * along : 0.16f + 0.84f * along * along);
                    spatMud += s.mud * hit;
                    spatSnow += s.snow * hit;
                }
                if (addMud > 0.f) mud += (1.f - mud) * std::min(1.f, addMud * dt);
                if (addSnow > 0.f) white += (1.f - white) * std::min(1.f, addSnow * dt);
                // Spray never covers what it hardly reaches, however long it goes on.
                if (spatMud > 0.02f) mud += std::max(0.f, std::min(1.f, 2.1f * spatMud) - mud) * std::min(1.f, (0.25f + 1.2f * spatMud) * dt);
                if (spatSnow > 0.02f) white += std::max(0.f, std::min(1.f, 1.8f * spatSnow) - white) * std::min(1.f, (0.2f + 0.9f * spatSnow) * dt);
                if (spatWet > 0.02f) wet += std::max(0.f, std::min(1.f, 2.6f * spatWet) - wet) * std::min(1.f, 7.f * dt);
                else if (wet > 0.f) wet = std::max(0.f, wet - dries);
                // Brown water leaves specks and a film, never a crust.
                if (spatSilt > 0.02f) mud += std::max(0.f, std::min(0.45f, 0.85f * spatSilt) - mud) * std::min(1.f, 4.f * dt);
                soiled |= addMud > 0.f || addSnow > 0.f || spatMud > 0.02f || spatSnow > 0.02f || spatWet > 0.02f;
                if (white > 0.f)
                {
                    white -= shed * dt;
                    if (!around.winter) white -= 0.30f * dt;
                }
                if (wash > 0.f || settle > 0.f)
                {
                    const float open = m_open[q] * (1.f / 255.f);
                    const float front = ahead * std::clamp((static_cast<float>(i) / m_nx - 0.72f) / 0.2f, 0.f, 1.f);
                    // What is left when most is gone comes off slower: streaks and corners.
                    mud -= wash * std::min(1.f, open + front) * (0.35f + 0.65f * mud) * 1.5f * dt;
                    white -= wash * 8.f * std::max(open, 0.15f) * dt;
                    if (settle > 0.f && open > 0.6f && white < 0.85f) white += settle * (open - 0.6f) * 2.5f * dt;
                }
                if (under)
                {
                    // Below the surface it is rinsed off, above it the splashes of a moving car do it.
                    const float high = at.y - around.waterLine;
                    float wash = 0.f;
                    if (high < 0.05f) { wash = 0.35f + 0.30f * std::min(speed, 6.f); wet = 1.f; }
                    else if (speed > 1.f && high < 2.6f) wash = 0.16f * std::min(speed, 6.f) * (1.f - high / 3.4f);
                    mud -= wash * dt;
                    white -= 2.5f * wash * dt;
                }
                if (around.wash > 0.f)
                {
                    // From the top down: what runs off the roof still has the sills before it.
                    const float high = static_cast<float>(j) / m_ny;
                    mud -= (0.12f + 0.28f * high + 0.10f * mud) * around.wash * dt;
                    white -= (0.35f + 0.6f * high) * around.wash * dt;
                }
                mud = std::max(0.f, mud);
                white = std::max(0.f, white);
                any |= mud > 0.004f || white > 0.004f;
                wetAny |= wet > 0.01f;
            }
    for (float v : m_wheels) any |= v > 0.004f;
    any |= wetAny;
    m_any = any;

    m_since_shown += dt;
    // Drops that only dry need no more than a picture a second.
    if (m_since_shown < (wetAny && !soiled && !under ? 1.f : 0.24f)) return;
    m_since_shown = 0.f;
    if (!any)
    {
        m_shown.reset();
        return;
    }
    Publish();
}

void BodyDirt::Publish()
{
    auto p = std::make_shared<Picture>();
    p->nx = m_nx; p->ny = m_ny; p->nz = m_nz;
    p->cells.resize(m_mud.size() * 2);
    auto byte = [](float v) { return static_cast<uint8_t>(std::clamp(v, 0.f, 1.f) * 255.f + 0.5f); };
    for (size_t i = 0; i < m_mud.size(); ++i) { p->cells[2 * i] = byte(m_mud[i]); p->cells[2 * i + 1] = byte(m_snow[i]); }
    if (std::any_of(m_wet.begin(), m_wet.end(), [](float v) { return v > 0.01f; }))
    {
        p->wet.resize(m_wet.size());
        for (size_t i = 0; i < m_wet.size(); ++i) p->wet[i] = byte(m_wet[i]);
    }
    p->wheels.resize(m_wheels.size());
    for (size_t i = 0; i < m_wheels.size(); ++i) p->wheels[i] = byte(m_wheels[i]);
    if (m_shown && m_shown->cells == p->cells && m_shown->wet == p->wet && m_shown->wheels == p->wheels) return;
    static std::atomic<uint32_t> ids{0};
    p->id = ++ids;
    m_shown = std::move(p);
}

std::shared_ptr<BodyDirt> BodyDirt::From(const Actor& a, const Picture& p)
{
    auto d = std::make_shared<BodyDirt>(a);
    d->Restore(p);
    return d->Clean() ? nullptr : d;
}

void BodyDirt::Restore(const Picture& p)
{
    if (p.nx != m_nx || p.ny != m_ny || p.nz != m_nz || p.cells.size() != m_mud.size() * 2 || p.wheels.size() != m_wheels.size()) return;
    for (size_t i = 0; i < m_mud.size(); ++i) { m_mud[i] = p.cells[2 * i] / 255.f; m_snow[i] = p.cells[2 * i + 1] / 255.f; }
    for (size_t i = 0; i < m_wet.size(); ++i) m_wet[i] = p.wet.size() == m_wet.size() ? p.wet[i] / 255.f : 0.f;
    for (size_t i = 0; i < m_wheels.size(); ++i) m_wheels[i] = p.wheels[i] / 255.f;
    m_any = true;
    Publish();
}

void BodyDirt::ShadeLamps(Actor& a, const Picture* p) const
{
    Pose pose;
    const bool dirty = p && p->nx == m_nx && p->ny == m_ny && p->nz == m_nz && p->cells.size() == m_mud.size() * 2 && PoseOf(a, pose);
    for (size_t f = 0; f < a.ar_flare_rt.size() && f < a.ar_flares.size(); ++f)
    {
        float& clarity = a.ar_flare_rt[f].clarity;
        clarity = 1.f;
        const auto& lamp = a.ar_flares[f];
        if (!dirty || lamp.type == 'd' || lamp.refNode >= a.ar_num_nodes || lamp.xNode >= a.ar_num_nodes || lamp.yNode >= a.ar_num_nodes) continue;
        const Vector3 ref = a.ar_nodes[lamp.refNode].AbsPosition;
        const Vector3 at = ref + (a.ar_nodes[lamp.xNode].AbsPosition - ref) * lamp.offsetX + (a.ar_nodes[lamp.yNode].AbsPosition - ref) * lamp.offsetY;
        // Between the cells, as the shader reads them.
        const Vector3 q = (pose.ToLocal(at) - m_lo) / m_cell - Vector3(0.5f, 0.5f, 0.5f);
        const int i = static_cast<int>(std::floor(q.x)), j = static_cast<int>(std::floor(q.y)), k = static_cast<int>(std::floor(q.z));
        float amount[2] = { 0.f, 0.f };
        for (int c = 0; c < 8; ++c)
        {
            const int x = i + (c & 1), y = j + (c >> 1 & 1), z = k + (c >> 2);
            const float share = (1.f - std::fabs(q.x - x)) * (1.f - std::fabs(q.y - y)) * (1.f - std::fabs(q.z - z)) / 255.f;
            const size_t cell = (static_cast<size_t>(std::clamp(z, 0, m_nz - 1)) * m_ny + std::clamp(y, 0, m_ny - 1)) * m_nx + std::clamp(x, 0, m_nx - 1);
            amount[0] += share * p->cells[2 * cell];
            amount[1] += share * p->cells[2 * cell + 1];
        }
        // What the clumps and the film of VehicleDirt.gd leave uncovered on a lens. Snow lets some light through.
        const auto cover = [](float v) { v = std::clamp(v, 0.f, 1.f); return v * v * (3.f - 2.f * v); };
        clarity = std::max(0.2f, (1.f - 0.78f * cover(amount[0])) * (1.f - 0.6f * cover(amount[1])));
    }
}

float BodyDirt::Sample(const std::vector<float>& field, const Vector3& local) const
{
    if (field.empty()) return 0.f;
    const Vector3 q = (local - m_lo) / m_cell;
    const int i = std::clamp(static_cast<int>(q.x), 0, m_nx - 1), j = std::clamp(static_cast<int>(q.y), 0, m_ny - 1), k = std::clamp(static_cast<int>(q.z), 0, m_nz - 1);
    return field[(static_cast<size_t>(k) * m_ny + j) * m_nx + i];
}

float BodyDirt::WetAbove() const
{
    float s = 0.f;
    int n = 0;
    for (int k = 0; k < m_nz; ++k)
        for (int j = m_ny * 3 / 5; j < m_ny * 9 / 10; ++j)
            for (int i = m_nx / 3; i < m_nx * 3 / 4; ++i) { s += m_wet[(static_cast<size_t>(k) * m_ny + j) * m_nx + i]; ++n; }
    return n ? s / n : 0.f;
}

float BodyDirt::TotalWet() const { float s = 0.f; for (float v : m_wet) s += v; return m_wet.empty() ? 0.f : s / m_wet.size(); }
float BodyDirt::TotalMud() const { float s = 0.f; for (float v : m_mud) s += v; return m_mud.empty() ? 0.f : s / m_mud.size(); }
float BodyDirt::TotalSnow() const { float s = 0.f; for (float v : m_snow) s += v; return m_snow.empty() ? 0.f : s / m_snow.size(); }

} // namespace RoR
