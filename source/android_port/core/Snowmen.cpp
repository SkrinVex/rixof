// SPDX-License-Identifier: GPL-3.0-or-later
#include "Snowmen.h"
#include "Collisions.h"
#include "RoRActor.h"
#include <algorithm>
#include <cmath>
#include <cstring>
#include <numeric>

namespace RoR {
using Ogre::Matrix3;
using Ogre::Quaternion;
using Ogre::Radian;
using Ogre::Vector3;

namespace {
constexpr float DENSITY = 420.f;            // kg/m3 of snow rolled by hand
constexpr float STEP = 1.f / 240.f;
constexpr float MOMENT = 0.02f;             // s: over how long a blow counts
constexpr float CRUSH = 52000.f;            // Pa that press this snow to crumbs
constexpr float BOND = 900.f;               // N between two pieces of a ball of 0.45 m
constexpr float NECK[2] = { 1100.f, 300.f }; // N between the balls: under the middle one, under the head
constexpr float SMALLEST = 0.24f;           // what melts below that is gone
constexpr float MELT_TIME = 150.f;          // s for a ball of 0.45 m on a summer day
constexpr float MAX_PUSH = 45000.f;         // N on a vehicle

float Random(uint32_t seed, int n)          // 0..1
{
    uint32_t h = seed * 2654435761u + uint32_t(n) * 668265263u + 12345u;
    h = (h ^ (h >> 15)) * 2246822519u;
    h = (h ^ (h >> 13)) * 3266489917u;
    return float((h ^ (h >> 16)) & 0xffffffu) / 16777215.f;
}

Quaternion Yaw(float a) { return Quaternion(Radian(a), Vector3::UNIT_Y); }

Matrix3 Turned(const Matrix3& m, const Quaternion& q)        // R m R^T
{
    const Vector3 c[3] = { q * Vector3::UNIT_X, q * Vector3::UNIT_Y, q * Vector3::UNIT_Z };
    Matrix3 out;
    float t[3][3];
    for (int i = 0; i < 3; ++i) for (int j = 0; j < 3; ++j) t[i][j] = c[0][i] * m.m[0][j] + c[1][i] * m.m[1][j] + c[2][i] * m.m[2][j];
    for (int i = 0; i < 3; ++i) for (int j = 0; j < 3; ++j) out.m[i][j] = t[i][0] * c[0][j] + t[i][1] * c[1][j] + t[i][2] * c[2][j];
    return out;
}

bool Finite(const Vector3& v) { return std::isfinite(v.x) && std::isfinite(v.y) && std::isfinite(v.z); }

bool Apart(const Vector3& alo, const Vector3& ahi, const Vector3& blo, const Vector3& bhi)
{
    return alo.x > bhi.x || alo.y > bhi.y || alo.z > bhi.z || blo.x > ahi.x || blo.y > ahi.y || blo.z > ahi.z;
}

/// Nearest point of a triangle, as weights of its corners.
Vector3 Nearest(const Vector3& p, const Vector3& a, const Vector3& b, const Vector3& c, float w[3])
{
    const Vector3 ab = b - a, ac = c - a, ap = p - a;
    const float d1 = ab.dotProduct(ap), d2 = ac.dotProduct(ap);
    const auto put = [&](float x, float y, float z) { w[0] = x; w[1] = y; w[2] = z; return a * x + b * y + c * z; };
    if (d1 <= 0.f && d2 <= 0.f) return put(1.f, 0.f, 0.f);
    const Vector3 bp = p - b;
    const float d3 = ab.dotProduct(bp), d4 = ac.dotProduct(bp);
    if (d3 >= 0.f && d4 <= d3) return put(0.f, 1.f, 0.f);
    const float vc = d1 * d4 - d3 * d2;
    if (vc <= 0.f && d1 >= 0.f && d3 <= 0.f) { const float v = d1 / (d1 - d3); return put(1.f - v, v, 0.f); }
    const Vector3 cp = p - c;
    const float d5 = ab.dotProduct(cp), d6 = ac.dotProduct(cp);
    if (d6 >= 0.f && d5 <= d6) return put(0.f, 0.f, 1.f);
    const float vb = d5 * d2 - d1 * d6;
    if (vb <= 0.f && d2 >= 0.f && d6 <= 0.f) { const float v = d2 / (d2 - d6); return put(1.f - v, 0.f, v); }
    const float va = d3 * d6 - d5 * d4;
    if (va <= 0.f && d4 - d3 >= 0.f && d5 - d6 >= 0.f) { const float v = (d4 - d3) / (d4 - d3 + d5 - d6); return put(0.f, 1.f - v, v); }
    const float k = 1.f / (va + vb + vc);
    return put(1.f - (vb + vc) * k, vb * k, vc * k);
}
} // namespace

// ---------------------------------------------------------------- the vehicles

struct Snowmen::Skin
{
    struct Tri { Vector3 p[3], v[3], lo, hi; int actor; int node[3]; };
    struct Wheel { Vector3 p[2], v[2]; float radius, spin; int actor; int node[2]; };
    struct Ball { Vector3 p, v; int actor, node; };         // of vehicles that have no surface to hit
    std::vector<Tri> tris;
    std::vector<Wheel> wheels;
    std::vector<Ball> balls;
    bool Empty() const { return tris.empty() && wheels.empty() && balls.empty(); }

    void Take(const Actor& a, int index, const Vector3& lo, const Vector3& hi, float dt)
    {
        const auto near = [&](const Vector3& p, float r) {
            return p.x > lo.x - r && p.y > lo.y - r && p.z > lo.z - r && p.x < hi.x + r && p.y < hi.y + r && p.z < hi.z + r;
        };
        const auto triangle = [&](const int* n) {
            Tri t;
            t.actor = index;
            t.lo = Vector3(1e9f, 1e9f, 1e9f);
            t.hi = -t.lo;
            for (int k = 0; k < 3; ++k)
            {
                const node_t& node = a.ar_nodes[n[k]];
                t.node[k] = n[k];
                t.p[k] = node.AbsPosition;
                t.v[k] = node.Velocity;
                if (!Finite(t.p[k]) || !Finite(t.v[k])) return;
                for (const Vector3& q : { t.p[k], t.p[k] - t.v[k] * dt })
                    for (int i = 0; i < 3; ++i) { t.lo[i] = std::min(t.lo[i], q[i]); t.hi[i] = std::max(t.hi[i], q[i]); }
            }
            if (!Apart(t.lo, t.hi, lo, hi)) tris.push_back(t);
        };
        const size_t had = tris.size();
        if (a.ar_num_collcabs >= 8)
            for (int i = 0; i < a.ar_num_collcabs; ++i)
            {
                const int cabIdx = a.ar_collcabs[i];
                if (!a.IsCabTriangleStretched(cabIdx)) triangle(&a.ar_cabs[cabIdx * 3]);
            }
        else
            for (int i = 0; i < a.ar_num_cabs; ++i)
                if (!a.IsCabTriangleStretched(i)) triangle(&a.ar_cabs[i * 3]);
        if (tris.size() == had && a.ar_num_collcabs < 8 && a.ar_num_cabs < 8)
            for (int i = 0; i < a.ar_num_nodes; ++i)
                if (near(a.ar_nodes[i].AbsPosition, 0.3f)) balls.push_back({ a.ar_nodes[i].AbsPosition, a.ar_nodes[i].Velocity, index, i });
        for (int i = 0; i < a.ar_num_wheels; ++i)
        {
            const wheel_t& w = a.ar_wheels[i];
            if (!w.wh_axis_node_0 || !w.wh_axis_node_1 || w.wh_radius < 0.05f) continue;
            const Vector3 hub = (w.wh_axis_node_0->AbsPosition + w.wh_axis_node_1->AbsPosition) * 0.5f;
            const Vector3 hub_v = (w.wh_axis_node_0->Velocity + w.wh_axis_node_1->Velocity) * 0.5f;
            if (!near(hub, w.wh_radius + hub_v.length() * dt + 0.2f)) continue;
            const Vector3 axis = (w.wh_axis_node_1->AbsPosition - w.wh_axis_node_0->AbsPosition).normalisedCopy();
            float spin = 0.f;
            for (int k = 0; k < w.wh_num_nodes; ++k)
            {
                const Vector3 r = w.wh_nodes[k]->AbsPosition - hub;
                spin += axis.dotProduct(r.crossProduct(w.wh_nodes[k]->Velocity - hub_v)) / std::max(r.squaredLength(), 0.01f);
            }
            if (w.wh_num_nodes > 0) spin /= float(w.wh_num_nodes);
            wheels.push_back({ { w.wh_axis_node_0->AbsPosition, w.wh_axis_node_1->AbsPosition }, { w.wh_axis_node_0->Velocity, w.wh_axis_node_1->Velocity },
                w.wh_radius, std::clamp(spin, -400.f, 400.f), index, { int(w.wh_axis_node_0->pos), int(w.wh_axis_node_1->pos) } });
        }
    }
};

// ---------------------------------------------------------------- building

const Snowmen::Cell& Snowmen::CellOf(const Snowman& s, const Part& p) const
{
    return PatternOf(m_kinds[s.kind].Pattern(p.ball)).cells[p.cell];
}

void Snowmen::Build(Snowman& s) const
{
    const Kind& kind = m_kinds[s.kind];
    s.parts.clear();
    s.bonds.clear();
    s.bodies.assign(1, Body());
    int first[MAX_BALLS + 1] = {};
    for (int b = 0; b < kind.balls; ++b)
    {
        s.ball_turn[b] = Yaw(Random(s.seed, 10 + b) * 6.283f) * Quaternion(Radian((Random(s.seed, 20 + b) - 0.5f) * 1.4f), Vector3::UNIT_X);
        first[b] = int(s.parts.size());
        const Pattern& pattern = PatternOf(kind.Pattern(b));
        for (size_t c = 0; c < pattern.cells.size(); ++c)
        {
            Part p;
            p.ball = int8_t(b);
            p.cell = int16_t(c);
            p.body = 0;
            s.parts.push_back(p);
            for (int other : pattern.cells[c].next)
                if (other > int(c)) s.bonds.push_back({ int16_t(first[b] + int(c)), int16_t(first[b] + other), 1.f, false });
        }
    }
    first[kind.balls] = int(s.parts.size());
    const int things = int(s.parts.size());
    for (size_t t = 0; t < kind.things.size(); ++t)
    {
        Part p;
        p.ball = int8_t(std::clamp(kind.things[t].ball, 0, kind.balls - 1));
        p.thing = int16_t(t);
        p.body = 0;
        s.parts.push_back(p);
    }
    s.bodies[0].pos = s.at;
    s.bodies[0].rot = Yaw(s.yaw);
    Stack(s);
    // The pieces that touch where one ball lies on the other, and what the things are stuck to
    for (int b = 0; b + 1 < kind.balls; ++b)
    {
        const float r0 = kind.radius[b] * s.size, r1 = kind.radius[b + 1] * s.size;
        float nearest = 1e9f;
        std::pair<int, int> best{ first[b], first[b + 1] };
        const size_t had = s.bonds.size();
        for (int i = first[b]; i < first[b + 1]; ++i)
            for (int j = first[b + 1]; j < first[b + 2]; ++j)
            {
                const float gap = s.parts[i].local.distance(s.parts[j].local) - (CellOf(s, s.parts[i]).radius * r0 + CellOf(s, s.parts[j]).radius * r1);
                if (gap < nearest) { nearest = gap; best = { i, j }; }
                if (gap < 0.0f) s.bonds.push_back({ int16_t(i), int16_t(j), 1.f, true });
            }
        if (s.bonds.size() == had) s.bonds.push_back({ int16_t(best.first), int16_t(best.second), 1.f, true });
    }
    for (int t = things; t < int(s.parts.size()); ++t)
    {
        const int b = s.parts[t].ball;
        int best = first[b];
        for (int i = first[b]; i < first[b + 1]; ++i)
            if (s.parts[i].local.squaredDistance(s.parts[t].local) < s.parts[best].local.squaredDistance(s.parts[t].local)) best = i;
        s.bonds.push_back({ int16_t(best), int16_t(t), 1.f, false });
    }
    s.start_mass = 0.f;
    for (const Part& p : s.parts) if (p.cell >= 0) s.start_mass += p.mass;
    Weigh(s, 0);
    Place(s);
}

void Snowmen::Stack(Snowman& s) const
{
    const Kind& kind = m_kinds[s.kind];
    Body& body = s.bodies[0];
    body.pos = s.at;
    body.rot = Yaw(s.yaw);
    Vector3 mid[MAX_BALLS];
    float r[MAX_BALLS];
    Vector3 up = Vector3::UNIT_Y;
    const Vector3 side(std::sin(s.lean_way), 0.f, std::cos(s.lean_way));
    for (int b = 0; b < kind.balls; ++b)
    {
        r[b] = kind.radius[b] * s.size * s.ball_left[b];
        if (b == 0) mid[b] = Vector3(0.f, r[b] * 0.88f, 0.f);
        else
        {
            const float a = s.lean * (b == 1 ? 1.f : 2.2f) + (Random(s.seed, 30 + b) - 0.5f) * 0.10f;
            up = Vector3::UNIT_Y * std::cos(a) + side * std::sin(a);
            mid[b] = mid[b - 1] + up * ((r[b] + r[b - 1]) * 0.80f);
        }
    }
    for (Part& p : s.parts)
    {
        if (p.body != 0) continue;
        const int b = p.ball;
        if (p.cell >= 0)
        {
            const Cell& c = CellOf(s, p);
            p.left = s.ball_left[b];
            p.turn = s.ball_turn[b];
            p.local = mid[b] + p.turn * (c.center * r[b]);
            p.radius = c.radius * r[b];
            p.mass = DENSITY * c.volume * 4.18879f * r[b] * r[b] * r[b];
        }
        else
        {
            const Thing& t = kind.things[p.thing];
            const float full = kind.radius[b];
            const float bump = t.at.length() > 0.6f * full ? Shape(s.ball_turn[b].Inverse() * t.at.normalisedCopy()) : 1.f;
            p.turn = t.turn;
            p.local = mid[b] + t.at * (s.size * s.ball_left[b] * bump);
            const Vector3 half = (t.hi - t.lo) * (0.5f * s.size);
            p.radius = std::max(0.02f, std::min({ half.x, half.y, half.z }));
            p.mass = std::max(0.02f, t.mass);
        }
    }
}

/// The centre of mass and the inertia of a body, from its parts.
void Snowmen::Weigh(Snowman& s, int index) const
{
    Body& body = s.bodies[index];
    float mass = 0.f;
    Vector3 mid = Vector3::ZERO;
    body.parts = 0;
    for (const Part& p : s.parts) if (p.body == index) { mass += p.mass; mid += p.local * p.mass; ++body.parts; }
    if (body.parts == 0 || mass <= 0.f) { body.parts = 0; body.inv_mass = 0.f; return; }
    mid = mid / mass;
    body.pos += body.rot * mid;
    float m[3][3] = {};
    body.reach = 0.f;
    for (Part& p : s.parts)
    {
        if (p.body != index) continue;
        p.local -= mid;
        const float own = 0.4f * p.mass * std::max(p.radius * p.radius, 0.0025f), d = p.local.squaredLength();
        for (int i = 0; i < 3; ++i) for (int j = 0; j < 3; ++j) m[i][j] += (i == j ? own + p.mass * d : 0.f) - p.mass * p.local[i] * p.local[j];
        body.reach = std::max(body.reach, std::sqrt(d) + p.radius * 1.7f);
    }
    // In grams per square centimetre so to speak: the determinant of a coal would be too small to invert.
    const float k = 3.f / (m[0][0] + m[1][1] + m[2][2]);
    for (auto& row : m) for (float& v : row) v *= k;
    body.inv_local = Matrix3(m[0][0], m[0][1], m[0][2], m[1][0], m[1][1], m[1][2], m[2][0], m[2][1], m[2][2]).Inverse();
    for (auto& row : body.inv_local.m) for (float& v : row) v *= k;
    body.mass = mass;
    body.inv_mass = 1.f / mass;
}

void Snowmen::Place(Snowman& s) const
{
    s.lo = Vector3(1e9f, 1e9f, 1e9f);
    s.hi = -s.lo;
    for (Part& p : s.parts)
    {
        if (p.body < 0) continue;
        const Body& b = s.bodies[p.body];
        p.pos = b.pos + b.rot * p.local;
        const float r = p.radius * 1.7f;
        for (int i = 0; i < 3; ++i) { s.lo[i] = std::min(s.lo[i], p.pos[i] - r); s.hi[i] = std::max(s.hi[i], p.pos[i] + r); }
    }
}

// ---------------------------------------------------------------- breaking

/// Whatever does not hang together any longer goes its own way.
void Snowmen::Split(Snowman& s)
{
    const int n = int(s.parts.size());
    std::vector<int> root(n);
    std::iota(root.begin(), root.end(), 0);
    const auto find = [&](int i) { while (root[i] != i) i = root[i] = root[root[i]]; return i; };
    for (const Bond& b : s.bonds)
        if (b.strength > 0.f && s.parts[b.a].body >= 0 && s.parts[b.a].body == s.parts[b.b].body) root[find(b.a)] = find(b.b);
    const int had = int(s.bodies.size());
    std::vector<uint8_t> changed(had, 0);
    for (int index = 0; index < had; ++index)
    {
        std::vector<std::pair<int, float>> groups;          // root, mass
        for (int i = 0; i < n; ++i)
        {
            if (s.parts[i].body != index) continue;
            const int r = find(i);
            auto it = std::find_if(groups.begin(), groups.end(), [r](const auto& g) { return g.first == r; });
            if (it == groups.end()) groups.push_back({ r, s.parts[i].mass }); else it->second += s.parts[i].mass;
        }
        if (groups.size() < 2) continue;
        // The part that stands keeps the lowest ball, otherwise the heaviest one goes on under the old number.
        size_t keep = 0;
        if (index == 0 && s.standing)
        {
            for (size_t g = 0; g < groups.size(); ++g)
                for (int i = 0; i < n; ++i) if (s.parts[i].body == 0 && s.parts[i].ball == 0 && s.parts[i].cell >= 0 && find(i) == groups[g].first) { keep = g; break; }
        }
        else for (size_t g = 1; g < groups.size(); ++g) if (groups[g].second > groups[keep].second) keep = g;
        const Body old = s.bodies[index];
        for (size_t g = 0; g < groups.size(); ++g)
        {
            if (g == keep) continue;
            const int to = int(s.bodies.size());
            Body b = old;
            b.still = 0.f;
            s.bodies.push_back(b);
            for (int i = 0; i < n; ++i) if (s.parts[i].body == index && find(i) == groups[g].first) s.parts[i].body = int16_t(to);
            Weigh(s, to);
            Body& fresh = s.bodies[to];
            fresh.vel = old.vel + old.ang.crossProduct(fresh.pos - old.pos);
        }
        if (index == 0 && s.standing) { Weigh(s, 0); Stack(s); Weigh(s, 0); }
        else
        {
            Weigh(s, index);
            Body& rest = s.bodies[index];
            rest.vel = old.vel + old.ang.crossProduct(rest.pos - old.pos);
        }
    }
    Changed(s);
}

void Snowmen::Free(Snowman& s, int part)
{
    for (Bond& b : s.bonds) if (b.a == part || b.b == part) b.strength = 0.f;
}

void Snowmen::Crumble(Snowman& s, int part, const Vector3& vel, int actor)
{
    Part& p = s.parts[part];
    if (p.body < 0) return;
    if (p.cell >= 0 && m_bursts.size() < 256) m_bursts.push_back({ Burst::CRUMBS, p.pos, vel, p.radius, actor });
    const int body = p.body;
    p.body = -1;
    Free(s, part);
    if (s.standing && body == 0) s.standing = false;
    Weigh(s, body);
    Changed(s);
}

/// Bonds that do not hold any longer.
void Snowmen::Tear(Snowman& s, float dt, float gravity)
{
    const Kind& kind = m_kinds[s.kind];
    const float fade = std::exp(-dt / MOMENT);
    const Vector3 fall(0.f, gravity * dt, 0.f);
    // What the bonds had to pass on: the blow a part got itself, less what it took for its own movement.
    std::vector<Vector3> passed(s.parts.size(), Vector3::ZERO);
    for (size_t i = 0; i < s.parts.size(); ++i)
    {
        Part& p = s.parts[i];
        if (p.body < 0) continue;
        const Body& b = s.bodies[p.body];
        const bool fixed = s.standing && p.body == 0;
        const Vector3 r = p.pos - b.pos;
        const Vector3 dv = fixed ? -fall : b.vel - b.vel_was + (b.ang - b.ang_was).crossProduct(r) - fall;
        passed[i] = p.blow - dv * p.mass;
        p.load = p.load * fade + passed[i].length();
    }
    for (size_t i = 0; i < s.bodies.size(); ++i)
    {
        Body& b = s.bodies[i];
        if (!b.parts) continue;
        b.jerk = b.jerk * fade + (b.vel - b.vel_was - fall);
        b.twist = b.twist * fade + (b.ang - b.ang_was);
    }
    bool torn = false;
    int chips = 0;
    // The necks
    for (int k = 0; k + 1 < kind.balls; ++k)
    {
        int body = -1, holding = 0, all = 0;
        float left = 1.f;
        for (const Bond& bond : s.bonds)
            if (bond.neck && s.parts[bond.b].ball == k + 1)
            {
                ++all;
                if (bond.strength <= 0.f || s.parts[bond.a].body < 0) continue;
                ++holding;
                body = s.parts[bond.a].body;
                left = std::min(s.parts[bond.a].left, s.parts[bond.b].left);
            }
        if (body < 0) continue;
        const float r = (kind.radius[k + 1] * s.size) / (k + 2 == kind.balls ? 0.22f : 0.32f) * left;
        const Body& b = s.bodies[size_t(body)];
        const Vector3 axis = b.rot * Vector3::UNIT_Y;
        Vector3 pull = Vector3::ZERO;                           // of the neck on what is above it
        for (size_t i = 0; i < s.parts.size(); ++i) if (s.parts[i].body == body && s.parts[i].ball > k) pull -= passed[i];
        const float along = pull.dotProduct(axis);
        s.neck[k] = s.neck[k] * fade + (pull - axis * along).length() + std::max(0.f, -along);
        const float hold = NECK[k + 2 == kind.balls ? 1 : 0] * r * r * (axis.y < 0.85f ? 0.3f : 1.f) * float(holding) / float(all);
        if (s.neck[k] / MOMENT < hold) continue;
        for (Bond& bond : s.bonds)
            if (bond.neck && bond.strength > 0.f && s.parts[bond.b].ball == k + 1)
            {
                bond.strength = 0.f;
                torn = true;
                if (chips++ < 3 && m_bursts.size() < 256) m_bursts.push_back({ Burst::CHIPS, (s.parts[bond.a].pos + s.parts[bond.b].pos) * 0.5f, b.vel, 0.05f, -1 });
            }
    }
    for (Bond& bond : s.bonds)
    {
        if (bond.strength <= 0.f || bond.neck) continue;
        Part &a = s.parts[bond.a], &b = s.parts[bond.b];
        if (a.body < 0 || b.body < 0 || a.body != b.body) { bond.strength = 0.f; torn = true; continue; }
        bool snap;
        if (b.thing >= 0)
        {
            const Thing& t = kind.things[b.thing];
            const Body& body = s.bodies[b.body];
            snap = body.jerk.length() + body.twist.length() * b.pos.distance(body.pos) > t.hold || b.blow.length() > b.mass * 1.5f + 0.4f;
        }
        else
        {
            const float r = kind.radius[a.ball] * s.size * a.left / 0.45f;
            snap = (a.load + b.load) / (5.f * MOMENT) > BOND * r * r;
        }
        if (!snap) continue;
        bond.strength = 0.f;
        torn = true;
        if (b.thing < 0 && chips++ < 5 && m_bursts.size() < 256)
            m_bursts.push_back({ Burst::CHIPS, (a.pos + b.pos) * 0.5f, s.bodies[a.body].vel, a.radius * 0.35f, -1 });
    }
    if (torn)
    {
        // A ball that has lost half of itself falls apart.
        int left[MAX_BALLS] = {}, together[MAX_BALLS] = {}, all[MAX_BALLS] = {};
        for (const Part& p : s.parts) if (p.cell >= 0) { ++all[p.ball]; if (p.body >= 0) ++left[p.ball]; }
        for (const Bond& b : s.bonds) if (b.strength > 0.f && !b.neck && s.parts[b.b].cell >= 0) ++together[s.parts[b.a].ball];
        for (Bond& b : s.bonds)
            if (b.strength > 0.f && !b.neck && s.parts[b.b].cell >= 0)
            {
                const int k = s.parts[b.a].ball;
                if (together[k] * 5 < all[k] * 6 || left[k] * 2 < all[k]) b.strength = 0.f;
            }
        if (s.standing)
        {
            // Only a thing that fell off leaves the rest standing.
            for (const Bond& b : s.bonds) if (b.strength <= 0.f && s.parts[b.b].cell >= 0 && !b.neck) { s.standing = false; break; }
        }
        Split(s);
    }
}

// ---------------------------------------------------------------- moving

struct Snowmen::Contact
{
    Body *a, *b;                    // b: none = the ground
    int part_a, part_b;
    Snowman *of_a, *of_b;
    Vector3 ra, rb, n, t1, t2;
    float bias, mu, mass_n, mass_t1, mass_t2;
    float jn = 0.f, j1 = 0.f, j2 = 0.f;
    float speed = 0.f;              // before anything was done about it
};

bool Snowmen::Meet(Snowman& s, const Skin& skin, float dt, float ahead, bool act)
{
    const Kind& kind = m_kinds[s.kind];
    bool met = false;
    std::vector<std::pair<int, Vector3>> crumbs;
    for (size_t i = 0; i < s.parts.size(); ++i)
    {
        Part& p = s.parts[i];
        if (p.body < 0) continue;
        Body& body = s.bodies[p.body];
        const bool snow = p.cell >= 0;
        const float r = snow ? p.radius * 0.98f : std::max(p.radius, 0.04f * s.size);
        // The nearest surface
        float best = r;
        Vector3 n, at, speed;
        int actor = -1, node[3] = { -1, -1, -1 };
        float share[3] = { 0.f, 0.f, 0.f };
        bool crossed = false;
        for (const Skin::Tri& t : skin.tris)
        {
            if (p.pos.x + r < t.lo.x || p.pos.x - r > t.hi.x || p.pos.y + r < t.lo.y || p.pos.y - r > t.hi.y || p.pos.z + r < t.lo.z || p.pos.z - r > t.hi.z) continue;
            const Vector3 a = t.p[0] - t.v[0] * ahead, b = t.p[1] - t.v[1] * ahead, c = t.p[2] - t.v[2] * ahead;
            float w[3];
            const Vector3 q = Nearest(p.pos, a, b, c, w);
            const Vector3 v = t.v[0] * w[0] + t.v[1] * w[1] + t.v[2] * w[2];
            Vector3 d = p.pos - q;
            float dist = d.length();
            const Vector3 flat = (b - a).crossProduct(c - a).normalisedCopy();
            // Which side it came from: a fast bumper passes the middle of a piece between two steps.
            const float now = (p.pos - a).dotProduct(flat), was = now - (body.vel + body.ang.crossProduct(p.pos - body.pos) - v).dotProduct(flat) * dt * 1.02f;
            const bool through = now * was < 0.f && std::min({ w[0], w[1], w[2] }) > 0.f;
            if (through) dist = -std::abs(now);
            if (dist >= best) continue;
            best = dist;
            crossed = through;
            n = through ? flat * (was > 0.f ? 1.f : -1.f) : dist > 1e-4f ? d / dist : flat * (now >= 0.f ? 1.f : -1.f);
            at = q; speed = v; actor = t.actor;
            for (int k = 0; k < 3; ++k) { node[k] = t.node[k]; share[k] = w[k]; }
        }
        for (const Skin::Wheel& w : skin.wheels)
        {
            const Vector3 a = w.p[0] - w.v[0] * ahead, b = w.p[1] - w.v[1] * ahead;
            const Vector3 axis = (b - a).normalisedCopy(), hub = (a + b) * 0.5f, d = p.pos - hub;
            const float half = (b - a).length() * 0.5f, along = d.dotProduct(axis);
            const Vector3 out = d - axis * along;
            const float far = out.length();
            if (std::abs(along) > half + r || far > w.radius + r || far < 1e-3f) continue;
            const float tread = far - w.radius, side = std::abs(along) - half;
            const float dist = std::max(tread, side);
            if (dist >= best) continue;
            best = dist;
            crossed = false;
            n = tread >= side ? out / far : axis * (along > 0.f ? 1.f : -1.f);
            at = p.pos - n * dist;
            speed = (w.v[0] + w.v[1]) * 0.5f + axis.crossProduct(at - hub) * w.spin;
            actor = w.actor;
            node[0] = w.node[0]; node[1] = w.node[1]; node[2] = -1;
            share[0] = share[1] = 0.5f; share[2] = 0.f;
        }
        for (const Skin::Ball& b : skin.balls)
        {
            const Vector3 d = p.pos - (b.p - b.v * ahead);
            const float dist = d.length() - 0.10f;
            if (dist >= best || dist < -0.099f) continue;
            best = dist;
            crossed = false;
            n = d / (dist + 0.10f);
            at = p.pos - n * dist; speed = b.v; actor = b.actor;
            node[0] = b.node; node[1] = node[2] = -1;
            share[0] = 1.f; share[1] = share[2] = 0.f;
        }
        if (actor < 0) continue;
        if (!act)       // asleep: what is parked against it does not wake it
        {
            if (speed.squaredLength() > 0.0036f) return true;
            continue;
        }
        met = true;
        const Vector3 arm = at - body.pos;
        const Vector3 rel = body.vel + body.ang.crossProduct(arm) - speed;
        const float vn = rel.dotProduct(n), depth = r - best;
        const float heft = body.parts == 1 ? body.mass : std::max(p.mass, body.mass * 0.2f);
        float push;
        if (snow)
        {
            // Snow gives way at a certain pressure, that is all it can do to a vehicle.
            const float most = CRUSH * 3.1416f * r * r;
            push = std::clamp(most / (0.5f * r) * depth - 0.6f * std::sqrt(most / (0.5f * r) * heft) * vn, 0.f, most);
            if (vn > 0.f) push *= std::max(0.f, 1.f - vn / 0.6f);           // pressed snow does not spring back
            if (depth > 0.3f * r && vn < 0.f) p.worn += -vn * dt / (0.7f * r);
            if (p.worn > 1.f || crossed || depth > 1.3f * r) crumbs.push_back({ int(i), speed * 0.75f + rel * 0.2f + n * 1.2f });
        }
        else push = std::max(0.f, (std::min(depth * 0.2f / dt, 1.5f) - vn) * p.mass / dt);
        const Vector3 slide = rel - n * vn;
        const float fast = slide.length();
        Vector3 j = n * (push * dt);
        if (fast > 1e-3f) j -= slide * (std::min(push * dt * 0.45f, heft * fast * 0.5f) / fast);
        const bool fixed = s.standing && p.body == 0;
        if (!fixed)
        {
            body.vel += j * body.inv_mass;
            body.ang += body.inv * arm.crossProduct(j);
        }
        p.blow += j;
        for (int k = 0; k < 3; ++k)
            if (node[k] >= 0) m_pushes.push_back({ actor, node[k], j * -share[k] });      // N s for now, see Step()
        if (snow && s.thud_wait <= 0.f && vn < -1.3f)
        {
            s.thud_wait = 0.28f;
            if (m_bursts.size() < 256) m_bursts.push_back({ Burst::THUD, at, speed, std::clamp(-vn / 14.f, 0.08f, 1.f) * std::clamp(kind.radius[p.ball] * s.size / 0.35f, 0.4f, 1.f), actor });
        }
        if (snow && s.standing && p.body == 0 && push * dt > 0.5f) s.standing = false;
    }
    for (const auto& [part, vel] : crumbs) Crumble(s, part, vel, skin.tris.empty() ? -1 : skin.tris[0].actor);
    if (!crumbs.empty()) Split(s);
    return met;
}

void Snowmen::Simulate(std::vector<Snowman*>& awake, const Skin& skin, const Around& around, float dt, float ahead)
{
    for (Snowman* sp : awake)
    {
        Snowman& s = *sp;
        s.thud_wait -= dt;
        for (Part& p : s.parts) p.blow = Vector3::ZERO;
        for (size_t i = 0; i < s.bodies.size(); ++i)
        {
            Body& b = s.bodies[i];
            b.vel_was = b.vel;
            b.ang_was = b.ang;
            b.on_ground = false;
            if (!b.parts) continue;
            b.inv = Turned(b.inv_local, b.rot);
            if (i == 0 && s.standing) { b.vel = b.ang = Vector3::ZERO; continue; }
            b.vel.y += around.gravity * dt;
            const bool wet = around.water && b.pos.y < around.waterLine;
            const float drag = wet ? 4.f : b.mass < 1.5f ? 0.7f : 0.05f;
            b.vel *= 1.f - drag * dt;
            if (wet) b.vel.y -= around.gravity * dt * 1.1f;
        }
        for (const Blow& blow : m_blows)
            if (blow.id == s.id && blow.part < int(s.parts.size()) && s.parts[blow.part].body >= 0)
            {
                Part& p = s.parts[blow.part];
                Body& b = s.bodies[p.body];
                p.blow += blow.impulse;
                if (s.standing && p.body == 0) s.standing = false;
                b.vel += blow.impulse * b.inv_mass;
                b.ang += b.inv * (p.pos - b.pos).crossProduct(blow.impulse);
            }
        if (!skin.Empty()) Meet(s, skin, dt, ahead, true);
    }

    // What lies on what
    std::vector<Contact> contacts;
    const auto touch = [&](Snowman* sa, int pa, Snowman* sb, int pb, const Vector3& at, const Vector3& n, float depth, float mu, float out) {
        Contact c;
        const int ia = sa->parts[pa].body;
        c.a = sa->standing && ia == 0 ? nullptr : &sa->bodies[ia];
        const int ib = sb ? sb->parts[pb].body : -1;
        c.b = !sb || (sb->standing && ib == 0) ? nullptr : &sb->bodies[ib];
        if (!c.a && !c.b) return;
        c.of_a = sa; c.of_b = sb; c.part_a = pa; c.part_b = pb;
        c.n = n;
        c.t1 = std::abs(n.x) < 0.7f ? n.crossProduct(Vector3::UNIT_X).normalisedCopy() : n.crossProduct(Vector3::UNIT_Z).normalisedCopy();
        c.t2 = n.crossProduct(c.t1);
        c.ra = c.a ? at - c.a->pos : Vector3::ZERO;
        c.rb = c.b ? at - c.b->pos : Vector3::ZERO;
        const auto mass = [&](const Vector3& d) {
            float k = 0.f;
            if (c.a) k += c.a->inv_mass + (c.a->inv * c.ra.crossProduct(d)).crossProduct(c.ra).dotProduct(d);
            if (c.b) k += c.b->inv_mass + (c.b->inv * c.rb.crossProduct(d)).crossProduct(c.rb).dotProduct(d);
            return k > 0.f ? 1.f / k : 0.f;
        };
        c.mass_n = mass(n); c.mass_t1 = mass(c.t1); c.mass_t2 = mass(c.t2);
        c.mu = mu;
        c.bias = std::min(std::max(depth - 0.004f, 0.f) * 0.2f / dt, out);
        Vector3 v = Vector3::ZERO;
        if (c.a) v += c.a->vel + c.a->ang.crossProduct(c.ra);
        if (c.b) v -= c.b->vel + c.b->ang.crossProduct(c.rb);
        c.speed = v.dotProduct(n);
        contacts.push_back(c);
    };
    for (Snowman* s : awake)
    {
        const Kind& kind = m_kinds[s->kind];
        float roof = -1e9f;
        const bool built = around.collisions && around.collisions->getStaticCollisionInfoInBox(Ogre::AxisAlignedBox(s->lo - 0.3f, s->hi + 0.3f), roof);
        for (size_t i = 0; i < s->parts.size(); ++i)
        {
            Part& p = s->parts[i];
            if (p.body < 0 || (s->standing && p.body == 0)) continue;
            Body& b = s->bodies[p.body];
            const float far = p.cell >= 0 ? p.radius * 1.75f : (kind.things[p.thing].hi - kind.things[p.thing].lo).length() * 0.6f * s->size;
            // The ground under its middle, taken as flat
            float h = around.ground ? around.ground->getHeightAt(p.pos.x, p.pos.z) : -1e9f;
            const Vector3 slope = around.ground ? around.ground->getNormalAt(p.pos.x, h, p.pos.z) : Vector3::UNIT_Y;
            float ground, fresh, top, bed;
            if (around.collisions && around.collisions->snowAt(p.pos.x, p.pos.z, ground, fresh, top, bed)) h = bed + (top - bed) * 0.6f;
            const bool low = (p.pos.y - h) * slope.y < far;
            const bool walls = built && p.pos.y - far < roof + 0.05f;
            if (!low && !walls) { p.sunk = 0.f; continue; }
            struct Spot { Vector3 at, n; float depth; } spots[5];
            int count = 0;
            const auto spot = [&](const Vector3& at, const Vector3& n, float depth) {
                if (count < 4) { spots[count++] = { at, n, depth }; return; }
                Spot* least = std::min_element(spots, spots + 4, [](const Spot& x, const Spot& y) { return x.depth < y.depth; });
                if (depth > least->depth) *least = { at, n, depth };
            };
            const auto corner = [&](const Vector3& c) {
                float depth = low ? (h - c.y) * slope.y : -1.f;
                Vector3 n = slope;
                if (walls && c.y < roof + 0.05f)
                {
                    Vector3 wn; float pen = 0.f; ground_model_t* gm = nullptr;
                    if (around.collisions->queryPointCollision(c, 0.015f, wn, pen, gm) && pen - 0.015f > depth) { depth = pen - 0.015f; n = wn; }
                }
                if (depth > -0.004f) spot(c, n, depth);
            };
            const Quaternion turn = b.rot * p.turn;
            if (p.cell >= 0)
            {
                const float scale = kind.radius[p.ball] * s->size * p.left;
                for (const Vector3& c : CellOf(*s, p).corners) corner(p.pos + turn * (c * scale));
            }
            else
            {
                const Thing& t = kind.things[p.thing];
                for (const Vector3& c : t.corners) corner(p.pos + turn * (c * (s->size * p.left)));
            }
            if (walls)      // a piece that flies fast does not go through a wall
            {
                Vector3 wn; float pen = 0.f; ground_model_t* gm = nullptr;
                if (around.collisions->queryPointCollision(p.pos, p.radius * 0.8f, wn, pen, gm) && wn.y < 0.7f) spot(p.pos - wn * p.radius * 0.8f, wn, pen);
            }
            float deepest = 0.f;
            for (int k = 0; k < count; ++k)
            {
                deepest = std::max(deepest, spots[k].depth);
                touch(s, int(i), nullptr, -1, spots[k].at, spots[k].n, spots[k].depth - p.sunk, p.cell >= 0 ? 0.55f : 0.45f, 1.5f);
            }
            p.sunk = std::min(p.sunk, deepest);
            if (count) b.on_ground = true;
        }
    }
    for (size_t x = 0; x < awake.size(); ++x)
        for (size_t y = x; y < awake.size(); ++y)
        {
            Snowman &s = *awake[x], &o = *awake[y];
            if (x != y && Apart(s.lo, s.hi, o.lo, o.hi)) continue;
            for (size_t i = 0; i < s.parts.size(); ++i)
            {
                const Part& p = s.parts[i];
                if (p.body < 0) continue;
                for (size_t j = x == y ? i + 1 : 0; j < o.parts.size(); ++j)
                {
                    const Part& q = o.parts[j];
                    if (q.body < 0 || (x == y && q.body == p.body)) continue;
                    if (p.thing >= 0 && q.thing >= 0) continue;
                    const float r = (p.radius + q.radius) * (p.cell >= 0 && q.cell >= 0 ? 0.86f : 0.9f);
                    const Vector3 d = p.pos - q.pos;
                    const float d2 = d.squaredLength();
                    if (d2 >= r * r || d2 < 1e-8f) continue;
                    const float dist = std::sqrt(d2);
                    const Vector3 n = d / dist;
                    touch(&s, int(i), &o, int(j), q.pos + n * (q.radius * 0.86f), n, r - dist, 0.5f, 0.5f);
                }
            }
        }
    const auto apply = [](Contact& c, const Vector3& j) {
        if (c.a) { c.a->vel += j * c.a->inv_mass; c.a->ang += c.a->inv * c.ra.crossProduct(j); }
        if (c.b) { c.b->vel -= j * c.b->inv_mass; c.b->ang -= c.b->inv * c.rb.crossProduct(j); }
    };
    const auto speed = [](const Contact& c) {
        Vector3 v = Vector3::ZERO;
        if (c.a) v += c.a->vel + c.a->ang.crossProduct(c.ra);
        if (c.b) v -= c.b->vel + c.b->ang.crossProduct(c.rb);
        return v;
    };
    for (int round = 0; round < 8; ++round)
        for (Contact& c : contacts)
        {
            const float n = std::max(0.f, c.jn + (c.bias - speed(c).dotProduct(c.n)) * c.mass_n);
            apply(c, c.n * (n - c.jn));
            c.jn = n;
            const Vector3 v = speed(c);
            float a = c.j1 - v.dotProduct(c.t1) * c.mass_t1, b = c.j2 - v.dotProduct(c.t2) * c.mass_t2;
            const float most = c.mu * c.jn, len = std::sqrt(a * a + b * b);
            if (len > most) { a *= most / len; b *= most / len; }
            apply(c, c.t1 * (a - c.j1) + c.t2 * (b - c.j2));
            c.j1 = a; c.j2 = b;
        }
    std::vector<std::pair<Snowman*, int>> burst;
    for (const Contact& c : contacts)
    {
        // A piece that comes down hard goes to crumbs.
        Part& fallen = c.of_a->parts[c.part_a];
        if (c.speed < -4.5f && !c.of_b && fallen.cell >= 0 && fallen.worn <= 1.f && (fallen.worn += (-c.speed - 4.5f) / 5.f) > 1.f) burst.push_back({ c.of_a, c.part_a });
        const Vector3 j = c.n * c.jn + c.t1 * c.j1 + c.t2 * c.j2;
        c.of_a->parts[c.part_a].blow += j;
        if (c.of_b) c.of_b->parts[c.part_b].blow -= j;
        // It lands with a thump.
        if (c.speed < -2.4f && c.a && c.a->mass > 2.f && !c.of_b && c.of_a->thud_wait <= 0.f && m_bursts.size() < 256)
        {
            c.of_a->thud_wait = 0.25f;
            m_bursts.push_back({ Burst::THUD, c.a->pos + c.ra, c.a->vel, std::clamp(-c.speed / 12.f, 0.05f, 0.6f) * std::clamp(c.a->mass / 30.f, 0.25f, 1.f), -1 });
        }
    }

    for (const auto& [of, part] : burst)
    {
        const int body = of->parts[part].body;
        if (body < 0) continue;
        Crumble(*of, part, of->bodies[body].vel * 0.5f + Vector3(0.f, 0.8f, 0.f), -1);
        Split(*of);
    }

    for (Snowman* sp : awake)
    {
        Snowman& s = *sp;
        Tear(s, dt, around.gravity);
        for (size_t i = 0; i < s.bodies.size(); ++i)
        {
            Body& b = s.bodies[i];
            if (!b.parts || (i == 0 && s.standing)) continue;
            if (b.on_ground)
            {
                b.ang *= 1.f - (b.parts == 1 ? 4.5f : 1.4f) * dt;       // it digs in where it rolls
                if (b.vel.squaredLength() < 0.04f) { b.vel *= 1.f - 4.f * dt; b.ang *= 1.f - 6.f * dt; }
            }
            if (!Finite(b.vel) || !Finite(b.ang)) b.vel = b.ang = Vector3::ZERO;
            const float v = b.vel.length(), w = b.ang.length();
            if (v > 70.f) b.vel *= 70.f / v;
            if (w > 30.f) b.ang *= 30.f / w;
            b.pos += b.vel * dt;
            Quaternion q = Quaternion(0.f, b.ang.x * 0.5f * dt, b.ang.y * 0.5f * dt, b.ang.z * 0.5f * dt) * b.rot;
            b.rot = Quaternion(b.rot.w + q.w, b.rot.x + q.x, b.rot.y + q.y, b.rot.z + q.z);
            b.rot.normalise();
            // Coals tremble for ever on their corners: what counts is whether it gets anywhere.
            const bool turned = b.mass > 0.2f && std::abs(b.rot.w * b.lies_rot.w + b.rot.x * b.lies_rot.x + b.rot.y * b.lies_rot.y + b.rot.z * b.lies_rot.z) < 0.9992f;
            if (turned || (b.pos - b.lies).squaredLength() > 1.5e-4f) { b.lies = b.pos; b.lies_rot = b.rot; b.still = 0.f; }
            else b.still += dt;
        }
        for (Part& p : s.parts)     // cloth sinks down where it lies
            if (p.thing >= 0 && p.body >= 0 && m_kinds[s.kind].things[p.thing].limp > 0.f && s.bodies[p.body].parts == 1)
                p.worn = std::clamp(p.worn + (s.bodies[p.body].on_ground && s.bodies[p.body].vel.squaredLength() < 1.f ? dt : -dt) / 0.35f, 0.f, 1.f);
        Place(s);
        s.revision = ++m_revision;
    }
}

void Snowmen::Step(const std::vector<std::unique_ptr<Actor>>& actors, const Around& around, float dt)
{
    m_pushes.clear();
    if (m_all.empty() || dt <= 0.f) { m_blows.clear(); return; }
    for (size_t i = 0; i < m_all.size();)
    {
        if (m_all[i].parts.empty()) { m_all.erase(m_all.begin() + long(i)); continue; }
        Melt(m_all[i], around.melt, dt);
        ++i;
    }

    // Who comes near whom
    Skin skin;
    std::vector<Snowman*> awake, asleep;
    std::vector<uint8_t> near(m_all.size(), 0);
    Vector3 lo(1e9f, 1e9f, 1e9f), hi = -lo;
    std::vector<int> there;
    for (size_t a = 0; a < actors.size(); ++a)
    {
        const Actor* actor = actors[a].get();
        if (!actor || actor->ar_num_nodes < 1) continue;
        const Vector3 v = actor->ar_nodes[0].Velocity;
        const float reach = 0.35f + v.length() * dt * 1.5f;
        const Vector3 alo = actor->ar_bounding_box.getMinimum() - reach, ahi = actor->ar_bounding_box.getMaximum() + reach;
        bool any = false;
        for (size_t i = 0; i < m_all.size(); ++i)
        {
            const Snowman& s = m_all[i];
            if (Apart(alo, ahi, s.lo, s.hi)) continue;
            any = true;
            near[i] = 1;
            for (int k = 0; k < 3; ++k) { lo[k] = std::min(lo[k], s.lo[k] - 0.3f); hi[k] = std::max(hi[k], s.hi[k] + 0.3f); }
        }
        if (any) there.push_back(int(a));
    }
    for (int a : there) skin.Take(*actors[size_t(a)], a, lo, hi, dt);
    for (size_t i = 0; i < m_all.size(); ++i)
    {
        Snowman& s = m_all[i];
        if (!s.awake && std::any_of(m_blows.begin(), m_blows.end(), [&](const Blow& b) { return b.id == s.id; })) s.awake = true;
        if (s.awake) awake.push_back(&s);
        else if (near[i] && !skin.Empty()) asleep.push_back(&s);
    }
    if (awake.empty() && asleep.empty()) { m_blows.clear(); return; }

    const int steps = std::clamp(int(std::ceil(dt / STEP - 0.01f)), 1, 24);
    const float h = dt / float(steps);
    for (int k = 0; k < steps; ++k)
    {
        const float ahead = h * float(steps - 1 - k);
        for (size_t i = 0; i < asleep.size();)
        {
            if (!Meet(*asleep[i], skin, h, ahead, false)) { ++i; continue; }
            asleep[i]->awake = true;
            for (Body& b : asleep[i]->bodies) b.still = 0.f;
            awake.push_back(asleep[i]);
            asleep.erase(asleep.begin() + long(i));
        }
        if (!awake.empty()) Simulate(awake, skin, around, h, ahead);
        m_blows.clear();
    }
    for (Snowman* s : awake)
    {
        bool rest = true;
        for (size_t i = 0; i < s->bodies.size(); ++i)
        {
            Body& b = s->bodies[i];
            if (b.parts && (b.pos.y < s->at.y - 200.f || !Finite(b.pos)))         // fell out of the world
            {
                for (size_t p = 0; p < s->parts.size(); ++p) if (s->parts[p].body == int(i)) { s->parts[p].body = -1; Free(*s, int(p)); }
                b.parts = 0;
            }
            if (b.parts && !(i == 0 && s->standing) && b.still < 0.7f) rest = false;
        }
        if (!rest) continue;
        for (Body& b : s->bodies) b.vel = b.ang = b.jerk = b.twist = Vector3::ZERO;
        for (Part& p : s->parts) p.load = 0.f;
        s->neck[0] = s->neck[1] = 0.f;
        s->awake = false;
        Changed(*s);
    }

    // N s -> N, for as long as the next batch lasts. One vehicle does not get more than the snow could do.
    if (m_pushes.empty()) return;
    std::sort(m_pushes.begin(), m_pushes.end(), [](const Push& a, const Push& b) { return a.actor != b.actor ? a.actor < b.actor : a.node < b.node; });
    size_t out = 0;
    for (size_t i = 1; i < m_pushes.size(); ++i)
        if (m_pushes[i].actor == m_pushes[out].actor && m_pushes[i].node == m_pushes[out].node) m_pushes[out].force += m_pushes[i].force;
        else m_pushes[++out] = m_pushes[i];
    m_pushes.resize(out + 1);
    for (size_t i = 0; i < m_pushes.size();)
    {
        size_t end = i;
        float sum = 0.f;
        for (; end < m_pushes.size() && m_pushes[end].actor == m_pushes[i].actor; ++end) sum += m_pushes[end].force.length() / dt;
        const float k = (sum > MAX_PUSH ? MAX_PUSH / sum : 1.f) / dt;
        for (; i < end; ++i) m_pushes[i].force *= k;
    }
}

// ---------------------------------------------------------------- melting

void Snowmen::Melt(Snowman& s, float warmth, float dt)
{
    s.melt_wait += dt;
    if (s.melt_wait < 0.4f) return;
    const float t = s.melt_wait;
    s.melt_wait = 0.f;
    if (warmth <= 0.f) { s.pool_wet = std::max(0.f, s.pool_wet - t * 0.2f); return; }

    const Kind& kind = m_kinds[s.kind];
    const float amount = warmth * t / MELT_TIME;
    bool fell = false, shrank = false;
    if (s.standing)
    {
        const float before = s.ball_left[0];
        for (int b = 0; b < kind.balls; ++b)
            s.ball_left[b] = std::max(0.f, s.ball_left[b] - amount / std::sqrt(std::max(kind.radius[b] * s.size, 0.05f) / 0.45f));
        shrank = s.ball_left[0] != before;
        if (s.lean == 0.f) s.lean_way = Random(s.seed, 40) * 6.283f;
        s.lean = 0.40f * std::pow(1.f - s.ball_left[0], 1.4f) + 1e-4f;
        // The head slides off, what is left of the snowman melts on.
        const int head = kind.balls - 1;
        const float loose = 0.60f + 0.08f * Random(s.seed, 41);
        if (s.ball_left[head] < loose)
            for (Bond& b : s.bonds) if (b.neck && b.strength > 0.f && s.parts[b.b].ball == head) { b.strength = 0.f; fell = true; }
        if (s.ball_left[0] < SMALLEST * 1.6f)
        {
            s.standing = false;
            s.awake = true;
        }
    }
    for (Bond& b : s.bonds)
    {
        const Part& p = s.parts[b.b];
        if (b.strength <= 0.f || p.thing < 0 || p.body < 0) continue;
        if (s.parts[b.a].left < kind.things[p.thing].melt * (0.92f + 0.16f * Random(s.seed, 50 + p.thing))) { b.strength = 0.f; fell = true; }
    }
    // What lies about shrinks where it is.
    for (size_t i = 0; i < s.bodies.size(); ++i)
    {
        Body& body = s.bodies[i];
        if (!body.parts || (i == 0 && s.standing)) continue;
        int cells = 0;
        float size = 0.f;
        const auto lowest = [&] {
            float low = 1e9f;
            for (const Part& p : s.parts)
                if (p.body == int(i) && p.cell >= 0)
                {
                    const float k = kind.radius[p.ball] * s.size * p.left;
                    const Vector3 at = body.rot * p.local;
                    const Quaternion turn = body.rot * p.turn;
                    for (const Vector3& c : CellOf(s, p).corners) low = std::min(low, at.y + (turn * (c * k)).y);
                }
            return low;
        };
        for (const Part& p : s.parts) if (p.body == int(i) && p.cell >= 0) { ++cells; size += p.mass; }
        if (!cells) continue;
        const float was = lowest();
        const float radius = std::cbrt(size / (DENSITY * 4.18879f));
        const float lose = amount / std::sqrt(std::max(radius, 0.05f) / 0.45f) * (0.45f / std::max(radius, 0.12f)) * 0.62f;
        float ratio = 1.f;
        for (size_t k = 0; k < s.parts.size(); ++k)
        {
            Part& p = s.parts[k];
            if (p.body != int(i) || p.cell < 0) continue;
            const float left = std::max(0.f, p.left - lose);
            ratio = left / std::max(p.left, 1e-3f);
            p.left = left;
            p.radius *= ratio;
            p.mass *= ratio * ratio * ratio;
            if (left < SMALLEST) { p.body = -1; Free(s, int(k)); fell = true; }
        }
        for (Part& p : s.parts) if (p.body == int(i)) p.local *= ratio;
        Weigh(s, int(i));
        shrank = true;
        if (!body.parts) continue;
        const float drop = was - lowest();
        if (std::isfinite(drop) && std::abs(drop) < 0.2f)
        {
            if (!s.awake) body.pos.y += drop;
            s.settle += std::abs(drop) / float(s.bodies.size());
        }
    }
    float snow = 0.f;
    for (const Part& p : s.parts) if (p.body >= 0 && p.cell >= 0) snow += p.mass;
    if (fell)
    {
        if (s.standing)
        {
            // The head is given a push the way it leans.
            Split(s);
            const Vector3 way = Yaw(s.yaw) * Vector3(std::sin(s.lean_way), 0.f, std::cos(s.lean_way));
            for (size_t i = 1; i < s.bodies.size(); ++i)
                if (s.bodies[i].parts > 3 && s.bodies[i].vel.squaredLength() < 1e-6f && !s.bodies[i].on_ground) s.bodies[i].vel = way * 0.45f;
        }
        else Split(s);
        s.awake = true;
        for (Body& b : s.bodies) b.still = 0.f;
    }
    if (s.standing) { Weigh(s, 0); Stack(s); Weigh(s, 0); }
    if (s.settle > 0.05f && snow > 0.f) { s.settle = 0.f; s.awake = true; for (Body& b : s.bodies) b.still = 0.f; }
    const float gone = 1.f - snow / std::max(s.start_mass, 1.f);
    if (snow > 0.f)
    {
        s.pool = std::max(s.pool, 1.25f * s.size * std::cbrt(std::clamp(gone, 0.f, 1.f)));
        s.pool_wet = std::min(1.f, s.pool_wet + t * 0.05f * warmth);
        s.bare = 0.f;
    }
    else
    {
        // Nothing left but what it wore: that goes too, once the puddle has dried.
        s.bare += t;
        s.pool_wet = std::max(0.f, s.pool_wet - t * warmth / 70.f);
        if (s.bare > 110.f)
        {
            const float k = std::max(0.f, 1.f - (s.bare - 110.f) / 3.f);
            for (Part& p : s.parts) p.left = k;
            if (k <= 0.f) s.parts.clear();
            shrank = true;
        }
        else shrank = shrank || s.pool_wet > 0.f;
    }
    if (shrank || fell) { if (!s.parts.empty()) Place(s); Changed(s); }
}

// ---------------------------------------------------------------- for the rest of the game

int Snowmen::Add(int kind, const Vector3& at, float yaw, float size, uint32_t seed, int tag)
{
    if (kind < 0 || kind >= int(m_kinds.size()) || Count() >= MAX_COUNT || !Finite(at)) return 0;
    Snowman s;
    s.id = m_next++;
    s.kind = kind;
    s.tag = tag;
    s.at = at;
    s.yaw = yaw;
    s.size = std::clamp(size, 0.4f, 2.5f);
    s.seed = seed;
    Build(s);
    Changed(s);
    m_all.push_back(std::move(s));
    return m_all.back().id;
}

bool Snowmen::Remove(int id)
{
    const auto it = std::find_if(m_all.begin(), m_all.end(), [id](const Snowman& s) { return s.id == id; });
    if (it == m_all.end()) return false;
    m_all.erase(it);
    return true;
}

void Snowmen::Clear() { m_all.clear(); m_pushes.clear(); m_blows.clear(); m_bursts.clear(); }

std::vector<Snowmen::Info> Snowmen::List() const
{
    std::vector<Info> out;
    for (const Snowman& s : m_all)
    {
        Info i;
        i.id = s.id; i.kind = s.kind; i.tag = s.tag; i.at = s.at; i.yaw = s.yaw; i.size = s.size;
        float snow = 0.f;
        for (const Part& p : s.parts) if (p.body >= 0 && p.cell >= 0) snow += p.mass;
        i.melted = 1.f - snow / std::max(s.start_mass, 1.f);
        i.moving = s.awake;
        i.untouched = s.standing && !s.awake && s.lean == 0.f && std::all_of(s.bonds.begin(), s.bonds.end(), [](const Bond& b) { return b.strength > 0.f; });
        i.revision = s.revision;
        out.push_back(i);
    }
    return out;
}

std::shared_ptr<const Snowmen::Picture> Snowmen::Draw(const Snowman& s) const
{
    if (s.picture && s.picture->revision == s.revision) return s.picture;
    const Kind& kind = m_kinds[s.kind];
    auto out = std::make_shared<Picture>();
    out->revision = s.revision;
    out->id = s.id;
    out->kind = s.kind;
    out->at = s.at;
    out->pool = s.pool;
    out->pool_wet = s.pool_wet;
    out->bones.resize(size_t(MAX_BALLS + CellCount()) + kind.things.size());
    for (Bone& b : out->bones) b.pos = s.at;
    // A ball that is still in one piece is drawn as one.
    int body[MAX_BALLS] = { -2, -2, -2 };
    bool whole[MAX_BALLS] = { true, true, true };
    for (const Part& p : s.parts)
        if (p.cell >= 0) { if (body[p.ball] == -2) body[p.ball] = p.body; whole[p.ball] = whole[p.ball] && p.body >= 0 && p.body == body[p.ball]; }
    for (const Bond& b : s.bonds) if (b.strength <= 0.f && !b.neck && s.parts[b.b].cell >= 0) whole[s.parts[b.b].ball] = false;
    int seen[MAX_BALLS] = {};
    for (const Part& p : s.parts)
    {
        if (p.body < 0) continue;
        const Body& b = s.bodies[p.body];
        const Quaternion turn = b.rot * p.turn;
        if (p.thing >= 0)
        {
            const Thing& t = kind.things[p.thing];
            Bone& bone = out->bones[size_t(ThingBone(p.thing))];
            bone = { p.pos, turn, s.size * p.left };
            if (p.worn > 0.f && t.limp > 0.f)
            {
                bone.flat = 1.f - t.limp * p.worn;
                for (const Vector3& c : t.corners) bone.low = std::min(bone.low, (turn * c).y * bone.size);
            }
            continue;
        }
        const int pattern = kind.Pattern(p.ball);
        const float scale = kind.radius[p.ball] * s.size * p.left;
        if (!whole[p.ball]) { out->whole = false; out->bones[size_t(CellBone(FirstCell(pattern) + p.cell))] = { p.pos, turn, scale }; }
        else if (!seen[p.ball]++) out->bones[size_t(pattern)] = { p.pos - turn * (CellOf(s, p).center * scale), turn, scale };
    }
    s.picture = out;
    return out;
}

std::shared_ptr<const Snowmen::Picture> Snowmen::PictureOf(int id) const
{
    for (const Snowman& s : m_all) if (s.id == id && !s.parts.empty()) return Draw(s);
    return nullptr;
}

std::vector<std::shared_ptr<const Snowmen::Picture>> Snowmen::Pictures() const
{
    std::vector<std::shared_ptr<const Picture>> out;
    out.reserve(m_all.size());
    for (const Snowman& s : m_all) if (!s.parts.empty()) out.push_back(Draw(s));
    return out;
}

bool Snowmen::BlockWalker(Vector3& pos, Vector3& vel, float dt)
{
    bool met = false;
    for (Snowman& s : m_all)
    {
        if (pos.x < s.lo.x - 0.5f || pos.x > s.hi.x + 0.5f || pos.z < s.lo.z - 0.5f || pos.z > s.hi.z + 0.5f || pos.y > s.hi.y || pos.y + 1.8f < s.lo.y) continue;
        for (size_t i = 0; i < s.parts.size(); ++i)
        {
            const Part& p = s.parts[i];
            if (p.body < 0 || p.cell < 0) continue;
            const float top = p.pos.y + p.radius - pos.y;
            if (top < 0.22f || p.pos.y - p.radius > pos.y + 1.7f) continue;     // steps over it
            Vector3 d(pos.x - p.pos.x, 0.f, pos.z - p.pos.z);
            const float dist = d.length(), room = 0.27f + p.radius * 0.95f;
            if (dist >= room) continue;
            d = dist > 1e-3f ? d / dist : Vector3::UNIT_X;
            const Body& b = s.bodies[p.body];
            const Vector3 rel = vel - b.vel;
            const float into = -rel.dotProduct(d);
            met = true;
            if (into > 0.f)
            {
                // Seventy-five kilos: a walk moves the small pieces, a run knocks the head off.
                const bool heavy = b.mass > 40.f;
                const float shove = heavy ? (into > 3.2f ? 75.f * into * 0.55f : 0.f) : b.mass * into * 0.8f;
                if (shove > 0.f && m_blows.size() < 64) m_blows.push_back({ s.id, int(i), (-d + Vector3(0.f, 0.15f, 0.f)) * shove });
                vel += d * into * (heavy ? 1.f : b.mass / (b.mass + 75.f));
            }
            if (b.mass > 12.f || b.inv_mass == 0.f) pos += d * std::min(room - dist, 3.f * dt + 0.01f);
        }
    }
    return met;
}

void Snowmen::Knock(int id, const Vector3& at, const Vector3& impulse)
{
    for (const Snowman& s : m_all)
    {
        if (s.id != id) continue;
        int best = -1;
        float nearest = 1e9f;
        for (size_t i = 0; i < s.parts.size(); ++i)
            if (s.parts[i].body >= 0 && s.parts[i].pos.squaredDistance(at) < nearest) { nearest = s.parts[i].pos.squaredDistance(at); best = int(i); }
        if (best >= 0) m_blows.push_back({ id, best, impulse });
    }
}

bool Snowmen::Occupied(const Vector3& at, float room) const
{
    return std::any_of(m_all.begin(), m_all.end(), [&](const Snowman& s) {
        const float dx = s.at.x - at.x, dz = s.at.z - at.z;
        return dx * dx + dz * dz < room * room && std::abs(s.at.y - at.y) < 3.f;
    });
}

float Snowmen::SnowLeft(int id) const
{
    float sum = 0.f;
    for (const Snowman& s : m_all) if (s.id == id) for (const Part& p : s.parts) if (p.body >= 0 && p.cell >= 0) sum += p.mass;
    return sum;
}

int Snowmen::BodyCount(int id) const
{
    int n = 0;
    for (const Snowman& s : m_all) if (s.id == id) for (const Body& b : s.bodies) n += b.parts > 0;
    return n;
}

float Snowmen::HighestAt(int id) const
{
    float top = -1e9f;
    for (const Snowman& s : m_all) if (s.id == id) for (const Part& p : s.parts) if (p.body >= 0 && p.cell >= 0) top = std::max(top, p.pos.y + p.radius - s.at.y);
    return top;
}

// ---------------------------------------------------------------- saves

namespace {
struct Pack
{
    std::vector<uint8_t> bytes;
    size_t at = 0;
    bool input = false, ok = true;
    template<class T> void One(T& v)
    {
        if (input)
        {
            if (at + sizeof(T) > bytes.size()) { ok = false; return; }
            std::memcpy(&v, bytes.data() + at, sizeof(T));
            at += sizeof(T);
        }
        else { const auto* p = reinterpret_cast<const uint8_t*>(&v); bytes.insert(bytes.end(), p, p + sizeof(T)); }
        if constexpr (std::is_same_v<T, float>) ok = ok && std::isfinite(v);
    }
    void One(Vector3& v) { One(v.x); One(v.y); One(v.z); ok = ok && v.squaredLength() < 1e12f; }
    void One(Quaternion& q) { One(q.w); One(q.x); One(q.y); One(q.z); }
    template<class... T> void operator()(T&... v) { (One(v), ...); }
};
} // namespace

std::vector<uint8_t> Snowmen::Save() const
{
    Pack p;
    int32_t version = 1, count = 0;
    for (const Snowman& s : m_all) count += !s.parts.empty();
    p(version, count);
    for (const Snowman& s : m_all)
    {
        if (s.parts.empty()) continue;
        Snowman c = s;
        int32_t kind = c.kind, tag = c.tag, parts = int32_t(c.parts.size()), bonds = int32_t(c.bonds.size()), bodies = int32_t(c.bodies.size());
        uint8_t standing = c.standing;
        p(kind, tag, c.at, c.yaw, c.size, c.seed, parts, bonds, bodies, standing);
        p(c.ball_left[0], c.ball_left[1], c.ball_left[2], c.lean, c.lean_way, c.pool, c.pool_wet, c.bare);
        for (Body& b : c.bodies) p(b.pos, b.rot);
        for (Part& q : c.parts) p(q.body, q.left, q.worn, q.local);
        for (Bond& b : c.bonds) { uint8_t holds = b.strength > 0.f; p(holds); }
    }
    return std::move(p.bytes);
}

bool Snowmen::Restore(const std::vector<uint8_t>& bytes)
{
    Pack p;
    p.bytes = bytes;
    p.input = true;
    int32_t version = 0, count = 0;
    p(version, count);
    if (!p.ok || version != 1 || count < 0 || count > MAX_COUNT) return false;
    std::vector<Snowman> all;
    for (int i = 0; i < count; ++i)
    {
        Snowman s;
        int32_t kind = 0, tag = 0, parts = 0, bonds = 0, bodies = 0;
        uint8_t standing = 0;
        p(kind, tag, s.at, s.yaw, s.size, s.seed, parts, bonds, bodies, standing);
        if (!p.ok || kind < 0 || kind >= int(m_kinds.size()) || s.size < 0.3f || s.size > 3.f || bodies < 1 || bodies > 256) return false;
        s.kind = kind;
        s.tag = tag;
        Build(s);
        if (parts != int(s.parts.size()) || bonds != int(s.bonds.size())) return false;
        s.standing = standing != 0;
        p(s.ball_left[0], s.ball_left[1], s.ball_left[2], s.lean, s.lean_way, s.pool, s.pool_wet, s.bare);
        s.bodies.assign(size_t(bodies), Body());
        for (Body& b : s.bodies) p(b.pos, b.rot);
        const Kind& k = m_kinds[kind];
        for (Part& q : s.parts)
        {
            p(q.body, q.left, q.worn, q.local);
            if (!p.ok || q.body < -1 || q.body >= bodies || q.left < 0.f || q.left > 1.01f) return false;
            if (q.cell < 0) continue;
            const Cell& c = CellOf(s, q);
            const float r = k.radius[q.ball] * s.size * q.left;
            q.radius = c.radius * r;
            q.mass = DENSITY * c.volume * 4.18879f * r * r * r;
        }
        for (Bond& b : s.bonds) { uint8_t holds = 0; p(holds); if (!holds) b.strength = 0.f; }
        if (!p.ok) return false;
        for (Body& b : s.bodies) if (b.rot.normalise() < 0.1f) return false;
        for (int b = 0; b < bodies; ++b) Weigh(s, b);
        if (s.standing) { Stack(s); Weigh(s, 0); }
        s.awake = !s.standing;
        s.id = m_next++;
        Place(s);
        all.push_back(std::move(s));
    }
    if (!p.ok) return false;
    Clear();
    m_all = std::move(all);
    for (Snowman& s : m_all) Changed(s);
    return true;
}

} // namespace RoR
