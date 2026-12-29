/*
    This source file is part of Rixof, a port of Rigs of Rods.

    Suspension setup for any vehicle. Trucks do not say which beams are their suspension, so it is found from how
    the vehicle carries its own weight: the nodes hang on their beams, the wheel hubs stand still, and the beams that
    give way are the springs. That also tells how far each of them moves per centimetre of wheel travel.
*/

#include "RoRActor.h"

#include <algorithm>
#include <array>
#include <cmath>
#include <vector>

using namespace Ogre;
using namespace RoR;

namespace {

constexpr float SUSPENSION_LIFT_SPEED = 0.15f; // m/s (coilover tuning slew)
constexpr float AIR_VENT_SPEED = 0.34f;        // m/s (fast dump valves when airing out!)
constexpr float AIR_LIFT_SPEED = 0.21f;        // m/s (pressurized tank lift)

inline int AirCornerSlot(const Actor::SuspensionCorner& c)
{
    return std::clamp(c.axle, 0, 1) * 2 + (c.side >= 0.0f ? 1 : 0);
}

bool IsShock(const beam_t& b) { return b.bounded == SHOCK1 || b.bounded == SHOCK2 || b.bounded == SHOCK3; }

float SpringRate(const beam_t& b)
{
    if ((b.bounded == SHOCK2 || b.bounded == SHOCK3) && b.shock)
        return 0.5f * (b.shock->springin + b.shock->springout);
    return b.k;
}

/// How much stiffer a part gets. Links that share the load with the springs also guide the wheel: they follow in part only.
float RateFactor(const Actor::SuspensionSpring& s, float spring)
{
    return (!s.shock && s.k > 1.0e6f) ? Math::Clamp(spring, 0.6f, 1.5f) : spring;
}

/// Change of length at rest with that factor: springs get stiffer as they move and end at their bump stops
float RestStretch(const Actor::SuspensionSpring& s, float factor)
{
    if (!s.shock)
        return s.stretch / factor;
    const bool in = s.stretch < 0.0f;
    const float end = std::fabs(in ? s.shortbound : s.longbound) * s.L;
    float rate = s.k, rise = 0.0f, mean = s.k;
    if (s.progressive)
    {
        rate = in ? s.base.springin : s.base.springout;
        rise = in ? s.base.sprogin : s.base.sprogout;
        mean = 0.5f * (s.base.springin + s.base.springout);
    }
    if (rate <= 0.0f || end <= 0.0f)
        return s.stretch / factor;
    const float force = mean * std::fabs(s.stretch) / factor;
    float lo = 0.0f, hi = end;
    for (int i = 0; i < 24; ++i)
    {
        const float x = 0.5f * (lo + hi);
        if (rate * x * (1.0f + rise * (x / end) * (x / end)) < force) lo = x; else hi = x;
    }
    return in ? -hi : hi;
}

} // namespace

void Actor::AnalyzeSuspension()
{
    if (m_susp.analyzed)
        return;
    m_susp.analyzed = true;
    m_susp.springs.clear();
    m_susp.corners.clear();
    const int count = std::min(ar_num_nodes, static_cast<int>(ar_initial_node_positions.size()));
    if (!ar_nodes || !ar_beams || ar_num_wheels <= 0 || count <= 0)
        return;

    // 1. Corners: wheels on one hub (twin tyres) belong together
    const Vector3 fwd = [&] {
        const auto& cam = ar_initial_node_positions;
        Vector3 f(-1.0f, 0.0f, 0.0f);
        if (ar_main_camera_node_pos >= 0 && ar_main_camera_node_dir >= 0 && ar_main_camera_node_pos < count && ar_main_camera_node_dir < count)
            f = ar_main_camera_dir_corr * (cam[ar_main_camera_node_pos] - cam[ar_main_camera_node_dir]);
        f.y = 0.0f;
        return f.squaredLength() > 1e-6f ? f.normalisedCopy() : Vector3(-1.0f, 0.0f, 0.0f);
    }();
    const Vector3 right = fwd.crossProduct(Vector3::UNIT_Y);
    std::vector<char> hub(count, 0), skip(count, 0);
    for (int i = 0; i < count; ++i)
        skip[i] = ar_nodes[i].nd_tyre_node || ar_nodes[i].nd_rim_node || ar_nodes[i].nd_immovable;
    float middle = 0.0f;
    for (int w = 0; w < ar_num_wheels; ++w)
    {
        const wheel_t& wh = ar_wheels[w];
        if (!wh.wh_axis_node_0 || !wh.wh_axis_node_1) continue;
        const int a = wh.wh_axis_node_0->pos, b = wh.wh_axis_node_1->pos;
        if (a < 0 || b < 0 || a >= count || b >= count) continue;
        hub[a] = hub[b] = 1;
        const Vector3 at = (ar_initial_node_positions[a] + ar_initial_node_positions[b]) * 0.5f;
        SuspensionCorner* home = nullptr;
        for (auto& c : m_susp.corners)
            if (c.at.distance(at) < 0.6f || c.hubs[0] == a || c.hubs[0] == b || c.hubs[1] == a || c.hubs[1] == b)
                home = &c;
        if (home)
        {
            home->wheels.push_back(w);
            home->more.push_back(a);
            home->more.push_back(b);
            continue;
        }
        SuspensionCorner c;
        c.at = at;
        c.hubs[0] = a;
        c.hubs[1] = b;
        c.wheels.push_back(w);
        m_susp.corners.push_back(c);
        middle += at.dotProduct(right);
    }
    if (m_susp.corners.empty())
        return;
    middle /= static_cast<float>(m_susp.corners.size());

    // 2. K u = weight, hubs held in height. Conjugate gradients with a 3x3 block per node.
    using V3 = std::array<double, 3>;
    struct Link { int a, b, beam; double k, n[3]; };
    std::vector<Link> links;
    std::vector<std::array<double, 9>> diag(count, std::array<double, 9>{});
    constexpr double LOOSE = 1.0; // N/m to the ground: keeps free mechanisms solvable, carries next to nothing
    for (auto& d : diag) d[0] = d[4] = d[8] = LOOSE;
    for (int i = 0; i < ar_num_beams; ++i)
    {
        const beam_t& b = ar_beams[i];
        if (!b.p1 || !b.p2 || b.bounded == ROPE || b.bm_inter_actor) continue;
        const int p = b.p1->pos, q = b.p2->pos;
        if (p < 0 || q < 0 || p >= count || q >= count || p == q || skip[p] || skip[q]) continue;
        const Vector3 dir = ar_initial_node_positions[p] - ar_initial_node_positions[q];
        const double len = dir.length();
        const double k = SpringRate(b);
        if (len < 1e-4 || !(k > 0.0) || !std::isfinite(k)) continue;
        Link l{p, q, i, std::min(k, 1e9), {dir.x / len, dir.y / len, dir.z / len}};
        for (int r = 0; r < 3; ++r)
            for (int c = 0; c < 3; ++c)
            {
                diag[p][r * 3 + c] += l.k * l.n[r] * l.n[c];
                diag[q][r * 3 + c] += l.k * l.n[r] * l.n[c];
            }
        links.push_back(l);
    }
    for (int i = 0; i < count; ++i)
    {
        auto& d = diag[i];
        if (hub[i]) { d[1] = d[3] = d[5] = d[7] = 0.0; d[4] = 1.0; }
        const double det = d[0] * (d[4] * d[8] - d[5] * d[7]) - d[1] * (d[3] * d[8] - d[5] * d[6]) + d[2] * (d[3] * d[7] - d[4] * d[6]);
        const double s = 1.0 / det;
        d = {(d[4] * d[8] - d[5] * d[7]) * s, (d[2] * d[7] - d[1] * d[8]) * s, (d[1] * d[5] - d[2] * d[4]) * s,
             (d[5] * d[6] - d[3] * d[8]) * s, (d[0] * d[8] - d[2] * d[6]) * s, (d[2] * d[3] - d[0] * d[5]) * s,
             (d[3] * d[7] - d[4] * d[6]) * s, (d[1] * d[6] - d[0] * d[7]) * s, (d[0] * d[4] - d[1] * d[3]) * s};
    }
    auto apply = [&](const std::vector<V3>& x, std::vector<V3>& out, bool held) {
        for (int i = 0; i < count; ++i)
            for (int r = 0; r < 3; ++r) out[i][r] = LOOSE * x[i][r];
        for (const Link& l : links)
        {
            const double f = l.k * ((x[l.a][0] - x[l.b][0]) * l.n[0] + (x[l.a][1] - x[l.b][1]) * l.n[1] + (x[l.a][2] - x[l.b][2]) * l.n[2]);
            for (int r = 0; r < 3; ++r) { out[l.a][r] += f * l.n[r]; out[l.b][r] -= f * l.n[r]; }
        }
        if (held)
            for (int i = 0; i < count; ++i) if (hub[i]) out[i][1] = 0.0;
    };
    std::vector<V3> u(count, V3{}), res(count, V3{}), z(count, V3{}), p(count, V3{}), kp(count, V3{});
    double weight = 0.0;
    for (int i = 0; i < count; ++i)
        if (!skip[i] && !hub[i])
        {
            res[i][1] = -9.81 * ar_nodes[i].mass;
            weight -= res[i][1];
        }
    auto precondition = [&] {
        double dot = 0.0;
        for (int i = 0; i < count; ++i)
        {
            const auto& d = diag[i];
            for (int r = 0; r < 3; ++r)
                z[i][r] = d[r * 3] * res[i][0] + d[r * 3 + 1] * res[i][1] + d[r * 3 + 2] * res[i][2];
            dot += z[i][0] * res[i][0] + z[i][1] * res[i][1] + z[i][2] * res[i][2];
        }
        return dot;
    };
    double rz = precondition();
    const double goal = rz * 1e-10;
    p = z;
    const int limit = std::clamp(20 * count, 2000, 12000);
    for (int it = 0; it < limit && rz > goal && rz > 0.0; ++it)
    {
        apply(p, kp, true);
        double pkp = 0.0;
        for (int i = 0; i < count; ++i) pkp += p[i][0] * kp[i][0] + p[i][1] * kp[i][1] + p[i][2] * kp[i][2];
        if (!(pkp > 0.0)) break;
        const double alpha = rz / pkp;
        for (int i = 0; i < count; ++i)
            for (int r = 0; r < 3; ++r) { u[i][r] += alpha * p[i][r]; res[i][r] -= alpha * kp[i][r]; }
        const double next = precondition();
        const double beta = next / rz;
        rz = next;
        for (int i = 0; i < count; ++i)
            for (int r = 0; r < 3; ++r) p[i][r] = z[i][r] + beta * p[i][r];
        m_susp.iterations = it + 1;
    }

    // 3. What the hubs carry, and which beams give way
    apply(u, kp, false);
    for (auto& c : m_susp.corners)
    {
        c.more.push_back(c.hubs[0]);
        c.more.push_back(c.hubs[1]);
        std::sort(c.more.begin(), c.more.end());
        c.more.erase(std::unique(c.more.begin(), c.more.end()), c.more.end());
        for (int n : c.more) c.load += static_cast<float>(kp[n][1]);
        c.along = c.at.dotProduct(fwd);
        c.side = c.at.dotProduct(right) - middle;
    }
    struct Part { int beam; double e, energy; bool shock; };
    std::vector<Part> parts;
    double total = 0.0, inShocks = 0.0;
    for (const Link& l : links)
    {
        const double e = (u[l.a][0] - u[l.b][0]) * l.n[0] + (u[l.a][1] - u[l.b][1]) * l.n[1] + (u[l.a][2] - u[l.b][2]) * l.n[2];
        const Part part{l.beam, e, l.k * e * e, IsShock(ar_beams[l.beam])};
        total += part.energy;
        if (part.shock) inShocks += part.energy;
        parts.push_back(part);
    }
    if (!(total > 0.0) || !std::isfinite(total) || weight <= 0.0)
        return;
    m_susp.shockShare = static_cast<float>(inShocks / total);
    const bool leaves = (inShocks < 0.4 * total) && (ar_num_wheels >= 4) && (ar_total_mass >= 250.0f); // springs made of ordinary beams (only on real 4+ wheel vehicles)
    std::sort(parts.begin(), parts.end(), [](const Part& a, const Part& b) { return a.energy > b.energy; });

    double taken = inShocks;
    for (const Part& part : parts)
    {
        const beam_t& b = ar_beams[part.beam];
        if (!part.shock)
        {
            if (!leaves || taken > 0.85 * total || part.energy < 0.01 * total || std::fabs(part.e) < 0.002 ||
                b.bm_type != BEAM_NORMAL || b.bounded != NOSHOCK)
                continue;
            taken += part.energy;
        }
        const Vector3 mid = (ar_initial_node_positions[b.p1->pos] + ar_initial_node_positions[b.p2->pos]) * 0.5f;
        int best = -1;
        float bestD = 1e9f;
        for (size_t c = 0; c < m_susp.corners.size(); ++c)
        {
            const float d = mid.distance(m_susp.corners[c].at);
            if (d < bestD) { bestD = d; best = static_cast<int>(c); }
        }
        if (best < 0 || bestD > 2.5f)
            continue;
        SuspensionSpring s;
        s.beam = part.beam;
        s.corner = best;
        s.stretch = static_cast<float>(part.e);
        s.energy = static_cast<float>(part.energy);
        s.shock = part.shock;
        s.k = b.k;
        s.d = b.d;
        s.L = ar_initial_beam_lengths[part.beam];
        s.shortbound = b.shortbound;
        s.longbound = b.longbound;
        s.progressive = b.bounded == SHOCK2 && b.shock;
        if (b.shock) s.base = *b.shock;
        m_susp.springs.push_back(s);
        m_susp.corners[best].sag += s.energy;
    }
    for (auto& c : m_susp.corners)
        c.sag = c.load > 50.0f ? c.sag / c.load : 0.0f;
    // Rubber mounts, cab springs and stiff links hardly move with the wheel, or nothing gives way there at all
    auto& springs = m_susp.springs;
    springs.erase(std::remove_if(springs.begin(), springs.end(), [&](const SuspensionSpring& s) {
        const float sag = m_susp.corners[s.corner].sag;
        return sag < 0.008f || sag > 1.5f || std::fabs(s.stretch) < 0.12f * sag || s.L < 0.05f;
    }), springs.end());
    for (auto& c : m_susp.corners)
        c.sag = 0.0f;
    for (const auto& s : springs)
        m_susp.corners[s.corner].sag += s.energy / m_susp.corners[s.corner].load;
    for (auto& s : springs)
    {
        s.share = s.energy / (m_susp.corners[s.corner].load * m_susp.corners[s.corner].sag);
        m_susp.corners[s.corner].springs++;
    }

    // 4. Front and rear axles, left and right pairs
    float lo = 1e9f, hi = -1e9f;
    for (const auto& c : m_susp.corners) { lo = std::min(lo, c.along); hi = std::max(hi, c.along); }
    m_susp.oneAxle = hi - lo < 0.5f;
    for (size_t i = 0; i < m_susp.corners.size(); ++i)
    {
        auto& c = m_susp.corners[i];
        c.axle = (!m_susp.oneAxle && c.along >= 0.5f * (lo + hi)) ? 0 : 1;
        for (size_t j = 0; j < m_susp.corners.size(); ++j)
            if (j != i && std::fabs(m_susp.corners[j].along - c.along) < 0.35f && m_susp.corners[j].side * c.side < 0.0f)
                c.pair = static_cast<int>(j);
    }
}

void Actor::SetSuspension(SuspensionTuning t)
{
    auto fit = [](float v, float lo, float hi, float stock) { return std::isfinite(v) ? Math::Clamp(v, lo, hi) : stock; };
    for (int a = 0; a < 2; ++a)
    {
        t.spring[a] = fit(t.spring[a], 0.4f, 3.0f, 1.0f);
        t.bump[a] = fit(t.bump[a], 0.2f, 3.0f, 1.0f);
        t.rebound[a] = fit(t.rebound[a], 0.2f, 3.0f, 1.0f);
        t.height[a] = fit(t.height[a], -0.12f, 0.15f, 0.0f);
        t.antiroll[a] = fit(t.antiroll[a], 0.0f, 2.0f, 0.0f);
    }
    for (int c = 0; c < 4; ++c)
        t.airTarget[c] = t.air ? fit(t.airTarget[c], -0.14f, 0.14f, 0.0f) : 0.0f;
    WakeParked();
    m_susp.tuning = t;
    if (!t.air)
    {
        m_susp.airCompressorOn = false;
        m_susp.airVentRate = 0.0f;
    }
    m_tune_susp_mul = 0.5f * (t.spring[0] + t.spring[1]);
    m_tune_ride_height = 0.5f * (t.height[0] + t.height[1]);
    ApplySuspension();
}

void Actor::SetAirSuspension(bool enabled, const float* targets4)
{
    if (enabled && !SupportsAirSuspension())
        return;
    auto t = m_susp.tuning;
    const bool turningOn = enabled && !t.air;
    t.air = enabled;
    if (targets4)
    {
        for (int c = 0; c < 4; ++c)
            t.airTarget[c] = std::isfinite(targets4[c]) ? Math::Clamp(targets4[c], -0.14f, 0.14f) : t.airTarget[c];
    }
    else if (!enabled)
    {
        for (int c = 0; c < 4; ++c) t.airTarget[c] = 0.0f;
    }
    if (turningOn)
        m_susp.airTankPsi = std::max(m_susp.airTankPsi, 135.0f);
    SetSuspension(t);
}

float Actor::GetAirCornerPsi(int slot) const
{
    if (slot < 0 || slot >= 4 || !m_susp.tuning.air || !SupportsAirSuspension())
        return 0.0f;
    const float h = m_susp.airHeight[slot];
    const float norm = Math::Clamp((h + 0.14f) / 0.28f, 0.0f, 1.0f);
    if (norm < 0.03f)
        return norm * 160.0f; // Aired out ("в пол") -> 0..5 PSI
    float cornerLoad = 3500.0f;
    for (const auto& c : m_susp.corners)
        if (AirCornerSlot(c) == slot && c.load > 50.0f) { cornerLoad = c.load; break; }
    const float loadBias = Math::Clamp(cornerLoad / 4500.0f, 0.5f, 1.8f) * 18.0f;
    return Math::Clamp(12.0f + norm * 88.0f + loadBias, 0.0f, 135.0f);
}

void Actor::SettleSuspension()
{
    m_susp.height[0] = m_susp.tuning.height[0];
    m_susp.height[1] = m_susp.tuning.height[1];
    for (int c = 0; c < 4; ++c)
        m_susp.airHeight[c] = m_susp.tuning.air ? m_susp.tuning.airTarget[c] : 0.0f;
    m_susp.airTankPsi = 145.0f;
    m_susp.airVentRate = 0.0f;
    m_susp.airCompressorOn = false;
    ApplySuspension();
}

void Actor::ApplySuspension()
{
    const SuspensionTuning& t = m_susp.tuning;
    m_susp.extras = false;
    if (t.isStock() && !m_susp.touched)
        return; // never costs or changes anything on a stock vehicle
    AnalyzeSuspension();
    m_susp.touched = true;
    m_step_limits_dirty = true;
    for (const SuspensionSpring& s : m_susp.springs)
    {
        const SuspensionCorner& c = m_susp.corners[s.corner];
        beam_t& b = ar_beams[s.beam];
        const int slot = AirCornerSlot(c);
        const float airH = t.air ? m_susp.airHeight[slot] : 0.0f;
        const float airMul = t.air ? Math::Clamp(1.0f + airH * 1.8f, 0.78f, 1.24f) : 1.0f;
        const float k = RateFactor(s, t.spring[c.axle] * airMul);
        const bool damper = s.shock || m_susp.shockShare < 0.15f; // beside real dampers the links are none
        const float bump = damper ? t.bump[c.axle] * std::sqrt(k) : 1.0f, rebound = damper ? t.rebound[c.axle] * std::sqrt(k) : 1.0f;
        b.k = s.k * k;
        if (b.shock)
        {
            b.shock->springin = s.base.springin * k;
            b.shock->springout = s.base.springout * k;
            b.shock->dampin = s.base.dampin * bump;
            b.shock->dampout = s.base.dampout * rebound;
        }
        // Old shocks and leaves know one damper rate for both ways; CalcSuspensionExtras() adds the difference
        b.d = s.d * bump;
        if (rebound != bump && (b.bounded == SHOCK1 || b.bounded == NOSHOCK))
            m_susp.extras = true;
        if ((t.antiroll[c.axle] > 0.0f && c.pair >= 0) || t.height[c.axle] < 0.0f
            || m_susp.height[c.axle] != t.height[c.axle]
            || t.air || std::fabs(m_susp.airHeight[slot]) > 1e-4f)
            m_susp.extras = true;
    }
    ApplySuspensionLengths();
}

void Actor::ApplySuspensionLengths()
{
    const SuspensionTuning& t = m_susp.tuning;
    const float minLim = t.air ? 0.56f : 0.70f;
    const float maxLim = t.air ? 1.40f : 1.30f;
    for (const SuspensionSpring& s : m_susp.springs)
    {
        const SuspensionCorner& c = m_susp.corners[s.corner];
        beam_t& b = ar_beams[s.beam];
        const int slot = AirCornerSlot(c);
        const float airH = m_susp.airHeight[slot];
        const float airMul = t.air ? Math::Clamp(1.0f + airH * 1.8f, 0.78f, 1.24f) : 1.0f;
        const float k = RateFactor(s, t.spring[c.axle] * airMul);
        // Stiffer springs sink less: take that out of their length, so that height is a setting of its own
        const float sink = s.share > 0.02f ? RestStretch(s, 1.0f) - RestStretch(s, k) : 0.0f;
        const float totalH = Math::Clamp(m_susp.height[c.axle] + airH, -0.16f, 0.18f);
        const float lift = -s.stretch * totalH / c.sag;
        const float length = Math::Clamp(s.L + sink + lift, minLim * s.L, maxLim * s.L);
        b.L = std::max(0.02f, b.L + length - b.refL);
        b.refL = length;
    }
}

float Actor::GetWheelCompression(const SuspensionCorner& c) const
{
    const int index = static_cast<int>(&c - m_susp.corners.data());
    float z = 0.0f;
    for (const SuspensionSpring& s : m_susp.springs)
    {
        if (s.corner != index) continue;
        const beam_t& b = ar_beams[s.beam];
        if (b.bm_broken || b.bm_disabled) return 0.0f;
        const float rest = b.refL + RestStretch(s, RateFactor(s, m_susp.tuning.spring[c.axle]));
        z += s.share * (b.p1->AbsPosition.distance(b.p2->AbsPosition) - rest) * c.sag / s.stretch;
    }
    return Math::Clamp(z, -0.5f, 0.5f);
}

void Actor::CalcSuspensionExtras()
{
    if (!m_susp.extras)
        return;
    const SuspensionTuning& t = m_susp.tuning;
    // The height changes like on air springs: let go at once, the body would fall on its stops and bend them
    bool moved = false, arrived = true;
    for (int a = 0; a < 2; ++a)
    {
        const float left = t.height[a] - m_susp.height[a];
        if (left == 0.0f) continue;
        const float step = SUSPENSION_LIFT_SPEED * m_step_dt;
        m_susp.height[a] = std::fabs(left) <= step ? t.height[a] : m_susp.height[a] + std::copysign(step, left);
        moved = true;
        arrived = arrived && m_susp.height[a] == t.height[a];
    }
    // Universal pneumatic air suspension: independent 4-corner bags + pressurized air tank + electric compressor!
    float ventNow = 0.0f;
    for (int slot = 0; slot < 4; ++slot)
    {
        const float target = t.air ? t.airTarget[slot] : 0.0f;
        const float diff = target - m_susp.airHeight[slot];
        if (std::fabs(diff) <= 1e-5f)
        {
            if (m_susp.airHeight[slot] != target)
            {
                m_susp.airHeight[slot] = target;
                moved = true;
            }
            continue;
        }
        if (diff < 0.0f)
        {
            // Airing out (dump valve opens): fast dramatic drop even without battery/tank pressure!
            const float step = AIR_VENT_SPEED * m_step_dt;
            m_susp.airHeight[slot] = std::fabs(diff) <= step ? target : m_susp.airHeight[slot] - step;
            ventNow += 0.35f;
            moved = true;
            arrived = arrived && m_susp.airHeight[slot] == target;
        }
        else
        {
            // Airing up: requires tank pressure (>20 PSI); speed scales smoothly with tank pressure
            if (t.air && m_susp.airTankPsi <= 20.0f)
            {
                arrived = false;
                continue;
            }
            const float psiScale = t.air ? Math::Clamp((m_susp.airTankPsi - 18.0f) / 70.0f, 0.25f, 1.0f) : 1.0f;
            const float step = AIR_LIFT_SPEED * psiScale * m_step_dt;
            const float dh = std::min(diff, step);
            m_susp.airHeight[slot] += dh;
            if (t.air)
                m_susp.airTankPsi = std::max(0.0f, m_susp.airTankPsi - dh * 105.0f);
            moved = true;
            arrived = arrived && m_susp.airHeight[slot] == target;
        }
    }
    const float ventK = std::min(1.0f, m_step_dt * 18.0f);
    m_susp.airVentRate += (std::min(1.0f, ventNow) - m_susp.airVentRate) * ventK;
    if (t.air)
    {
        const bool hasPower = ar_engine ? HasLightPower() : ar_trailer_has_power;
        if (hasPower && (m_susp.airTankPsi < 112.0f || (m_susp.airCompressorOn && m_susp.airTankPsi < 148.0f)))
        {
            m_susp.airCompressorOn = true;
            const bool altCharging = HasIceEngine() && ar_engine->isRunning();
            const float fillRate = altCharging ? 15.0f : 9.0f;
            m_susp.airTankPsi = std::min(150.0f, m_susp.airTankPsi + fillRate * m_step_dt);
            if (!altCharging && ar_engine)
                ar_battery_charge = std::max(0.0f, ar_battery_charge - 0.0022f * m_step_dt);
        }
        else
        {
            m_susp.airCompressorOn = false;
        }
    }
    else
    {
        m_susp.airCompressorOn = false;
    }
    if (moved)
    {
        if (arrived) ApplySuspension(); else ApplySuspensionLengths();
        if (!m_susp.extras) return;
    }
    for (auto& c : m_susp.corners)
        c.roll = 0.0f;
    for (auto& c : m_susp.corners)
    {
        if (c.pair < 0 || t.antiroll[c.axle] <= 0.0f || c.sag <= 0.0f) continue;
        const SuspensionCorner& other = m_susp.corners[c.pair];
        if (other.sag <= 0.0f || ar_wheels[c.wheels[0]].wh_is_detached || ar_wheels[other.wheels[0]].wh_is_detached) continue;
        const float rate = 0.5f * (c.load / c.sag + other.load / other.sag);
        const float twist = Math::Clamp(GetWheelCompression(c) - GetWheelCompression(other), -0.25f, 0.25f);
        c.roll = t.antiroll[c.axle] * rate * twist;
    }
    for (const SuspensionSpring& s : m_susp.springs)
    {
        const SuspensionCorner& c = m_susp.corners[s.corner];
        const beam_t& b = ar_beams[s.beam];
        if (b.bm_broken || b.bm_disabled) continue;
        Vector3 dir = b.p1->AbsPosition - b.p2->AbsPosition;
        if (dir.normalise() < 1e-4f) continue;
        float push = -c.roll * s.share * c.sag / s.stretch;
        const float totalH = m_susp.height[c.axle] + m_susp.airHeight[AirCornerSlot(c)];
        if (totalH < 0.0f && s.k <= 1.0e6f && c.sag > 0.0f)
        {
            // A shortened spring comes loose once the body lies on its stops: it must not pull it on into them
            const float sense = s.stretch < 0.0f ? 1.0f : -1.0f;
            const float loose = (b.p1->AbsPosition.distance(b.p2->AbsPosition) - b.L) * sense;
            const float cut = std::fabs(s.stretch * totalH / c.sag);
            if (loose > 0.0f)
                push += sense * std::min(loose, cut) * ((b.shock && b.bounded != SHOCK1) ? (sense > 0.0f ? b.shock->springout : b.shock->springin) : b.k);
        }
        if (b.bounded == SHOCK1 || b.bounded == NOSHOCK)
        {
            const bool damper = s.shock || m_susp.shockShare < 0.15f;
            const float v = (b.p1->Velocity - b.p2->Velocity).dotProduct(dir);
            if (damper && v > 0.0f)
            {
                const float extra = s.d * (t.rebound[c.axle] - t.bump[c.axle]) * std::sqrt(RateFactor(s, t.spring[c.axle]));
                const float hold = 0.5f / (m_step_dt * (b.p1->inv_mass + b.p2->inv_mass + 1e-6f));
                push -= Math::Clamp(extra, -hold, hold) * v;
            }
        }
        b.p1->Forces += dir * push;
        b.p2->Forces -= dir * push;
    }
}

Actor::SuspensionAxle Actor::GetSuspensionAxle(int axle) const
{
    SuspensionAxle out;
    float load = 0.0f, sag = 0.0f, damp[2] = {0.0f, 0.0f}, factor = 0.0f;
    for (size_t i = 0; i < m_susp.corners.size(); ++i)
    {
        const SuspensionCorner& c = m_susp.corners[i];
        if (c.axle != axle || c.springs == 0) continue;
        out.corners++;
        if (c.pair >= 0) out.pairs++;
        load += c.load;
        sag += c.sag * c.load;
        float wheel[2] = {0.0f, 0.0f};
        for (const SuspensionSpring& s : m_susp.springs)
        {
            if (s.corner != static_cast<int>(i)) continue;
            factor += c.load * s.share * RateFactor(s, m_susp.tuning.spring[axle]);
            if (!s.shock && m_susp.shockShare >= 0.15f) continue;
            const beam_t& b = ar_beams[s.beam];
            float in = s.d, back = s.d;
            if (b.bounded == SHOCK2) { in = s.base.dampin; back = s.base.dampout; }
            if (b.bounded == SHOCK3) { in = s.base.dampin * s.base.dslowin; back = s.base.dampout * s.base.dslowout; }
            const float ratio = s.stretch / c.sag;
            wheel[0] += in * ratio * ratio;
            wheel[1] += back * ratio * ratio;
        }
        for (int k = 0; k < 2; ++k)
            damp[k] += c.load * wheel[k] / (2.0f * std::sqrt(c.load / c.sag * c.load / 9.81f));
    }
    if (load <= 0.0f)
        return out;
    const SuspensionTuning& t = m_susp.tuning;
    out.sag = sag / factor;
    out.frequency = std::sqrt(9.81f / out.sag) / 6.2831853f;
    out.bump = damp[0] / load * t.bump[axle];
    out.rebound = damp[1] / load * t.rebound[axle];
    return out;
}

void Actor::PushDown(float speed)
{
    WakeParked();
    // Not the wheels: they would only be pressed into the ground
    std::vector<char> wheel(ar_num_nodes, 0);
    for (int w = 0; w < ar_num_wheels; ++w)
    {
        if (ar_wheels[w].wh_axis_node_0) wheel[ar_wheels[w].wh_axis_node_0->pos] = 1;
        if (ar_wheels[w].wh_axis_node_1) wheel[ar_wheels[w].wh_axis_node_1->pos] = 1;
    }
    for (int i = 0; i < ar_num_nodes; ++i)
        if (!ar_nodes[i].nd_tyre_node && !ar_nodes[i].nd_rim_node && !wheel[i])
            ar_nodes[i].Velocity.y -= speed;
}
