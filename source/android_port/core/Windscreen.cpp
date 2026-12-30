// SPDX-License-Identifier: GPL-3.0-or-later
#include "Windscreen.h"
#include <algorithm>
#include <atomic>
#include <cmath>
#include <numeric>
#include <unordered_map>

namespace RoR {
using Ogre::Vector2;
using Ogre::Matrix3;
using Ogre::Vector3;

namespace {
constexpr float RAD = 0.01745329252f;
constexpr float STEADY = 0.76f, QUICK = 1.12f;      // strokes there and back per second

float Hash(uint32_t n)
{
    n = (n ^ 61u) ^ (n >> 16);
    n *= 9u;
    n ^= n >> 4;
    n *= 0x27d4eb2du;
    n ^= n >> 15;
    return static_cast<float>(n & 0xFFFFFFu) / 16777215.f;
}

/// From the coordinates of the .truck file to ar_initial_node_positions
Vector3 FileShift(const Actor& a)
{
    return a.ar_nodes_spawn_offsets.empty() || a.ar_initial_node_positions.empty() ? Vector3(0, 0, 0) : a.ar_initial_node_positions[0] - a.ar_nodes_spawn_offsets[0];
}

/// Which vertices belong together: joined by triangles or in the same place. The number of any one of them stands for all.
std::vector<uint32_t> Pieces(const std::vector<Vector3>& p, const std::vector<uint32_t>& idx)
{
    std::vector<uint32_t> root(p.size());
    std::iota(root.begin(), root.end(), 0u);
    const auto find = [&root](uint32_t i) { while (root[i] != i) i = root[i] = root[root[i]]; return i; };
    std::unordered_map<uint64_t, uint32_t> weld;
    for (uint32_t i = 0; i < p.size(); ++i)
    {
        const auto k = [](float v) { return static_cast<uint64_t>(static_cast<int64_t>(std::lround(v * 1500.f)) + 1000000) & 0x1FFFFFu; };
        const auto it = weld.emplace(k(p[i].x) | k(p[i].y) << 21 | k(p[i].z) << 42, i).first;
        root[find(i)] = find(it->second);
    }
    for (size_t t = 0; t + 2 < idx.size(); t += 3) { root[find(idx[t])] = find(idx[t + 1]); root[find(idx[t + 2])] = find(idx[t + 1]); }
    for (uint32_t i = 0; i < root.size(); ++i) root[i] = find(i);
    return root;
}
}

void CutPieces(const Actor& a, FlexBodyInstance& fb)
{
    for (const MeshCut& c : a.ar_mesh_cuts)
    {
        if (c.mesh != fb.GetMeshName()) continue;
        const std::vector<Vector3> p = fb.RestPositions(a);
        const std::vector<uint32_t>& idx = fb.GetIndices();
        const std::vector<uint32_t> piece = Pieces(p, idx);
        const Vector3 shift = FileShift(a);
        std::vector<uint8_t> stays(p.size(), 0);
        for (uint32_t i : idx)
        {
            const Vector3 q = p[i] - shift;
            if (q.x < c.lo.x || q.y < c.lo.y || q.z < c.lo.z || q.x > c.hi.x || q.y > c.hi.y || q.z > c.hi.z) stays[piece[i]] = 1;
        }
        std::vector<uint8_t> keep(idx.size() / 3);
        for (size_t t = 0; t < keep.size(); ++t) keep[t] = stays[piece[idx[3 * t]]];
        if (std::find(keep.begin(), keep.end(), 0) != keep.end()) fb.KeepTriangles(keep);
    }
}

std::shared_ptr<Windscreen> Windscreen::Make(Actor& a, const WindscreenDef& def, bool isRear)
{
    if (def.mesh.empty()) return nullptr;
    BodyDirt::Pose rest;
    if (!BodyDirt::RestPose(a, rest)) return nullptr;
    // The part with the glass: of a mesh with several materials the one that is called glass or window.
    int part = -1;
    for (int i = 0; i < static_cast<int>(a.ar_flexbodies.size()); ++i)
    {
        const auto& fb = a.ar_flexbodies[i];
        if (fb.GetMeshName() != def.mesh) continue;
        std::string m = fb.GetMaterialName();
        std::transform(m.begin(), m.end(), m.begin(), [](unsigned char c) { return static_cast<char>(std::tolower(c)); });
        if (part < 0 || m.find("glass") != std::string::npos || m.find("window") != std::string::npos) part = i;
    }
    if (part < 0) return nullptr;
    FlexBodyInstance& fb = a.ar_flexbodies[part];
    std::vector<Vector3> p = fb.RestPositions(a);
    const std::vector<uint32_t>& idx = fb.GetIndices();
    if (p.size() < 3 || idx.size() < 3) return nullptr;
    for (Vector3& q : p) q = rest.ToLocal(q);

    // Panes: triangles joined at their corners.
    const std::vector<uint32_t> piece = Pieces(p, idx);
    struct Pane { Vector3 n = Vector3(0, 0, 0), c = Vector3(0, 0, 0); float area = 0.f; };
    std::unordered_map<uint32_t, Pane> panes;
    float back = 1e9f, front = -1e9f, top = -1e9f;
    for (size_t t = 0; t + 2 < idx.size(); t += 3)
    {
        const Vector3 &A = p[idx[t]], &B = p[idx[t + 1]], &C = p[idx[t + 2]];
        Vector3 n = (B - A).crossProduct(C - A) * 0.5f;
        const float area = n.length();
        if (!isRear ? (n.x < 0.f) : (n.x > 0.f)) n = -n;    // facing outwards (front +X or rear -X), whichever way it is wound
        Pane& q = panes[piece[idx[t]]];
        q.n += n; q.c += (A + B + C) * (area / 3.f); q.area += area;
        for (const Vector3& v : { A, B, C }) { back = std::min(back, v.x); front = std::max(front, v.x); top = std::max(top, v.y); }
    }
    float largest = 0.f;
    const auto is_target = [&](const Pane& q) {
        if (q.area < 0.02f) return false;
        const Vector3 n = q.n.normalisedCopy();
        if (!isRear)
            return n.x > 0.30f && std::fabs(n.z) < 0.6f && q.c.x / q.area > (back + front) * 0.5f;
        const bool spans_body = (front - back) > 1.2f;
        return n.x < -0.20f && std::fabs(n.z) < 0.65f && (!spans_body || q.c.x / q.area <= (back + front) * 0.5f);
    };
    for (auto& kv : panes) if (is_target(kv.second)) largest = std::max(largest, kv.second.area);
    if (largest <= 0.f) return nullptr;

    auto w = std::make_shared<Windscreen>();
    w->m_part = part;
    w->m_back = back;
    w->m_top = top;
    Vector3 n(0, 0, 0), c(0, 0, 0);
    float area = 0.f;
    std::vector<uint8_t> chosen(p.size(), 0);
    for (auto& kv : panes)
        if (is_target(kv.second) && kv.second.area > 0.3f * largest) { n += kv.second.n; c += kv.second.c; area += kv.second.area; kv.second.area = -1.f; }
    for (uint32_t i = 0; i < p.size(); ++i) { const auto it = panes.find(piece[i]); chosen[i] = it != panes.end() && it->second.area < 0.f; }
    w->m_n = n.normalisedCopy();
    w->m_center = c / area;
    // Straight across the vehicle; for rear glass u runs left-to-right as viewed from behind the vehicle so u x n still points up.
    const Vector3 right = !isRear
        ? Vector3(-a.ar_dirt_axis.z, 0.f, a.ar_dirt_axis.x)
        : Vector3(a.ar_dirt_axis.z, 0.f, -a.ar_dirt_axis.x);
    const Vector3 level(right.dotProduct(rest.along), right.dotProduct(rest.up), right.dotProduct(rest.side));
    w->m_u = (level - w->m_n * level.dotProduct(w->m_n)).normalisedCopy();
    w->m_v = w->m_u.crossProduct(w->m_n).normalisedCopy();
    if (w->m_v.y < 0.f) w->m_v = -w->m_v;

    std::vector<Vector2> flat(p.size());
    std::vector<float> rise(p.size());
    float u0 = 1e9f, u1 = -1e9f, v0 = 1e9f, v1 = -1e9f;
    for (uint32_t i = 0; i < p.size(); ++i)
    {
        const Vector3 d = p[i] - w->m_center;
        flat[i] = Vector2(d.dotProduct(w->m_u), d.dotProduct(w->m_v));
        rise[i] = d.dotProduct(w->m_n);
        if (!chosen[i]) continue;
        u0 = std::min(u0, flat[i].x); u1 = std::max(u1, flat[i].x);
        v0 = std::min(v0, flat[i].y); v1 = std::max(v1, flat[i].y);
    }
    w->m_w = u1 - u0;
    w->m_h = v1 - v0;
    if (w->m_w < 0.3f || w->m_h < 0.15f) return nullptr;
    w->m_center += w->m_u * ((u0 + u1) * 0.5f) + w->m_v * ((v0 + v1) * 0.5f);
    const Vector2 corner(u0, v0);
    std::vector<Vector2> uv2(p.size());
    for (uint32_t i = 0; i < p.size(); ++i)
    {
        flat[i] = Vector2(flat[i].x - corner.x, flat[i].y - corner.y);
        // Other glass: outside of 0..1, still in metres, so that drops on it have their right size.
        uv2[i] = chosen[i] ? Vector2(flat[i].x / w->m_w, flat[i].y / w->m_h) : Vector2(-8.f, 0.f);
    }

    // Two sheets for one pane: the blades run on the outer one.
    std::vector<uint32_t> tris;
    for (size_t t = 0; t + 2 < idx.size(); t += 3)
    {
        if (!chosen[idx[t]]) continue;
        for (int k = 0; k < 3; ++k) tris.push_back(idx[t + k]);
    }
    std::vector<float> best(W * H, -1e9f);
    w->m_cells.assign(W * H, { 0, 0.f, 0.f });
    w->m_on.assign(W * H, 0);
    const auto rebuild = [&](const std::vector<uint32_t>& list) {
        for (size_t t = 0; t + 2 < list.size(); t += 3)
        {
            const Vector2 &A = flat[list[t]], &B = flat[list[t + 1]], &C = flat[list[t + 2]];
            const float det = (B.x - A.x) * (C.y - A.y) - (C.x - A.x) * (B.y - A.y);
            if (std::fabs(det) < 1e-9f) continue;
            const float cu = w->m_w / W, cv = w->m_h / H;
            const int i0 = std::max(0, static_cast<int>(std::min({ A.x, B.x, C.x }) / cu) - 1), i1 = std::min(W - 1, static_cast<int>(std::max({ A.x, B.x, C.x }) / cu) + 1);
            const int j0 = std::max(0, static_cast<int>(std::min({ A.y, B.y, C.y }) / cv) - 1), j1 = std::min(H - 1, static_cast<int>(std::max({ A.y, B.y, C.y }) / cv) + 1);
            for (int j = j0; j <= j1; ++j)
                for (int i = i0; i <= i1; ++i)
                {
                    const float x = (i + 0.5f) * cu, y = (j + 0.5f) * cv;
                    const float a1 = ((x - A.x) * (C.y - A.y) - (C.x - A.x) * (y - A.y)) / det;
                    const float b1 = ((B.x - A.x) * (y - A.y) - (x - A.x) * (B.y - A.y)) / det;
                    if (a1 < -1e-3f || b1 < -1e-3f || a1 + b1 > 1.001f) continue;
                    const float h = rise[list[t]] * (1.f - a1 - b1) + rise[list[t + 1]] * a1 + rise[list[t + 2]] * b1;
                    const size_t q = static_cast<size_t>(j) * W + i;
                    if (h <= best[q] + 1e-5f) continue;
                    best[q] = h;
                    w->m_cells[q] = { static_cast<uint16_t>(t / 3), a1, b1 };
                    w->m_on[q] = 1;
                }
        }
    };
    if (tris.size() / 3 > 65000) return nullptr;
    rebuild(tris);
    w->m_tris = tris;
    for (uint32_t i : tris) w->m_flat.push_back(flat[i]);
    for (int q = 0; q < W * H; ++q)
        if (w->m_on[q])
            w->m_list.push_back(static_cast<uint16_t>(q));
    if (w->m_list.size() < 200) return nullptr;
    // Around the glass the nearest of it, for blades that lie half on the rubber.
    std::vector<uint16_t> ring = w->m_list, next;
    std::vector<uint8_t> have = w->m_on;
    while (!ring.empty())
    {
        next.clear();
        for (uint16_t q : ring)
        {
            const int i = q % W, j = q / W;
            const int at[4][2] = { { i - 1, j }, { i + 1, j }, { i, j - 1 }, { i, j + 1 } };
            for (const auto& s : at)
            {
                if (s[0] < 0 || s[1] < 0 || s[0] >= W || s[1] >= H) continue;
                const size_t o = static_cast<size_t>(s[1]) * W + s[0];
                if (have[o]) continue;
                have[o] = 1;
                w->m_cells[o] = w->m_cells[q];
                next.push_back(static_cast<uint16_t>(o));
            }
        }
        ring.swap(next);
    }
    // Which way the normals of the mesh point: compare with the frame they are in.
    {
        const auto& M = fb.GetFrameBasis();
        BodyDirt::Pose now;
        w->m_flip.assign(tris.size() / 3, 1);
        if (BodyDirt::PoseOf(a, now))
        {
            const Vector3 out = now.along * w->m_n.x + now.up * w->m_n.y + now.side * w->m_n.z;
            for (size_t t = 0; t < w->m_flip.size(); ++t)
                if (out.dotProduct(M * (fb.GetNormals()[tris[3 * t]] + fb.GetNormals()[tris[3 * t + 1]] + fb.GetNormals()[tris[3 * t + 2]])) < 0.f) w->m_flip[t] = -1;
        }
    }
    fb.SetUV2s(std::move(uv2));

    w->m_reached.assign(W * H, 0);
    const Vector3 zero = w->m_center - w->m_u * (w->m_w * 0.5f) - w->m_v * (w->m_h * 0.5f);
    const Vector3 shift = FileShift(a);
    // What is mounted on the body goes with the nearest spot of the glass.
    {
        int far[4] = { 1 << 20, 1 << 20, 1 << 20, 1 << 20 };
        for (uint16_t q : w->m_list)
        {
            const int i = q % W, j = q / W, x = std::abs(i - W / 2), y = 2 * std::abs(j - H / 2);
            const int away[4] = { i + 3 * y, W - 1 - i + 3 * y, 2 * j + 3 * x, 2 * (H - 1 - j) + 3 * x };
            for (int n = 0; n < 4; ++n)
                if (away[n] < far[n]) { far[n] = away[n]; w->m_corner[n] = q; }
        }
    }
    const Matrix3 own = w->Own(p), to_own = own.Inverse();
    w->m_own_n = to_own * w->m_n; w->m_own_u = to_own * w->m_u; w->m_own_v = to_own * w->m_v;
    const auto mount = [&](const Vector3& at) {
        Mount m;
        m.u = std::clamp((at - zero).dotProduct(w->m_u), 0.f, w->m_w);
        m.v = std::clamp((at - zero).dotProduct(w->m_v), 0.f, w->m_h);
        uint32_t k[3];
        float s, t;
        Vector2 beyond;
        w->Spot(m.u, m.v, k, s, t, beyond);
        m.off = to_own * (at - (p[k[0]] * (1.f - s - t) + p[k[1]] * s + p[k[2]] * t));
        return m;
    };
    for (const WiperDef& d : def.wipers)
    {
        if (w->m_wipers.size() >= MAX_WIPERS || d.blade < 0.05f || std::fabs(d.sweep) < 5.f) continue;
        Wiper q;
        q.def = d;
        const Vector3 at = rest.ToLocal(d.pivot + shift);
        q.u = (at - zero).dotProduct(w->m_u); q.v = (at - zero).dotProduct(w->m_v);
        q.mount = mount(at);
        const float turn = d.sweep > 0.f ? 1.f : -1.f;
        for (uint16_t cell : w->m_list)
        {
            const float x = (cell % W + 0.5f) * w->m_w / W - q.u, y = (cell / W + 0.5f) * w->m_h / H - q.v;
            const float r = std::hypot(x, y);
            // Where along the blade a point this far from the pivot is, with the blade at an angle to the arm.
            const float ct = std::cos(d.tilt * RAD), st = std::sin(d.tilt * RAD);
            const float disc = r * r - d.arm * d.arm * st * st;
            if (disc < 0.f) continue;
            const float t = -d.arm * ct + std::sqrt(disc);
            if (std::fabs(t) > d.blade * 0.5f) continue;
            const float lean = std::atan2(t * st, d.arm + t * ct);
            float angle = std::atan2(y, x) - lean - d.park * RAD;
            angle = std::remainder(angle * turn, 6.2831853f);
            const float share = angle / std::fabs(d.sweep * RAD);
            const float slack = 0.008f / std::max(0.05f, r) / std::fabs(d.sweep * RAD);
            if (share < -slack || share > 1.f + slack) continue;
            q.reach.push_back({ std::clamp(share, 0.f, 1.f), cell, t / d.blade + 0.5f });
            w->m_reached[cell] = 1;
        }
        std::sort(q.reach.begin(), q.reach.end(), [](const Reach& l, const Reach& r) { return l.at < r.at; });
        w->m_wipers.push_back(std::move(q));
    }
    for (const WindscreenDef::Nozzle& nozzle : def.nozzles)
    {
        if (w->m_nozzles.size() >= MAX_JETS) break;
        w->m_drawn.push_back(!nozzle.hidden);
        const Vector3 at = rest.ToLocal(nozzle.at + shift);
        const float u = (at - zero).dotProduct(w->m_u);
        w->m_nozzles.push_back(mount(at));
        // Upper half of the glass, a little to the outside of the nozzle.
        w->m_hits.push_back(Vector2(std::clamp(u + (u - w->m_w * 0.5f) * 0.25f, w->m_w * 0.12f, w->m_w * 0.88f), w->m_h * 0.62f));
    }
    for (auto* f : { &w->m_water, &w->m_mud, &w->m_snow, &w->m_film }) f->assign(W * H, 0.f);
    w->m_box.assign(MX * MY, 0.f);
    w->m_box_wet.assign(MX * MY, 0.f);
    return w;
}

float Windscreen::Stroke(float phase) { return 0.5f - 0.5f * std::cos(phase * 6.2831853f); }

/// The triangle a place on the pane lies in and where in it. Next to the glass: the nearest place on its edge and how far beyond.
int Windscreen::Spot(float u, float v, uint32_t k[3], float& s, float& t, Vector2& beyond) const
{
    const float cu = std::clamp(u, 0.f, m_w), cv = std::clamp(v, 0.f, m_h);
    const int i = std::min(W - 1, static_cast<int>(cu / m_w * W)), j = std::min(H - 1, static_cast<int>(cv / m_h * H));
    const Cell& c = m_cells[static_cast<size_t>(j) * W + i];
    const Vector2 at(u, v), corner[3] = { m_flat[3 * c.tri], m_flat[3 * c.tri + 1], m_flat[3 * c.tri + 2] };
    const Vector2 &A = corner[0], &B = corner[1], &C = corner[2];
    for (int n = 0; n < 3; ++n) k[n] = m_tris[3 * c.tri + n];
    const float det = (B.x - A.x) * (C.y - A.y) - (C.x - A.x) * (B.y - A.y);
    s = ((u - A.x) * (C.y - A.y) - (C.x - A.x) * (v - A.y)) / det;
    t = ((B.x - A.x) * (v - A.y) - (u - A.x) * (B.y - A.y)) / det;
    beyond = Vector2(0.f, 0.f);
    if (s >= 0.f && t >= 0.f && s + t <= 1.f) return c.tri;
    float best = 1e9f;
    for (int n = 0; n < 3; ++n)
    {
        const Vector2 &P = corner[n], &Q = corner[(n + 1) % 3];
        const Vector2 way(Q.x - P.x, Q.y - P.y);
        const float f = std::clamp(((at.x - P.x) * way.x + (at.y - P.y) * way.y) / std::max(1e-9f, way.x * way.x + way.y * way.y), 0.f, 1.f);
        const Vector2 off(at.x - P.x - way.x * f, at.y - P.y - way.y * f);
        const float d = off.x * off.x + off.y * off.y;
        if (d >= best) continue;
        best = d;
        beyond = off;
        const float share[3] = { 1.f - f, f, 0.f };         // of P, Q and the third corner
        s = share[(1 - n + 3) % 3];
        t = share[(2 - n + 3) % 3];
    }
    return c.tri;
}

/// Three directions that go with the glass, from four places at its edges: whatever the vehicle does and however old the mesh is.
Matrix3 Windscreen::Own(const std::vector<Vector3>& p) const
{
    Vector3 at[4];
    for (int n = 0; n < 4; ++n)
    {
        const Cell& c = m_cells[m_corner[n]];
        at[n] = p[m_tris[3 * c.tri]] * (1.f - c.a - c.b) + p[m_tris[3 * c.tri + 1]] * c.a + p[m_tris[3 * c.tri + 2]] * c.b;
    }
    const Vector3 x = (at[1] - at[0]).normalisedCopy();
    Vector3 y = at[3] - at[2];
    y = (y - x * x.dotProduct(y)).normalisedCopy();
    Matrix3 m;
    m.SetColumn(0, x);
    m.SetColumn(1, y);
    m.SetColumn(2, x.crossProduct(y));
    return m;
}

/// Where a place on the pane is now. Past the edge the surface goes on straight, with the slope it has there.
void Windscreen::Glass(const Actor& a, float u, float v, Vector3& pos, Vector3& normal) const
{
    const auto& fb = a.ar_flexbodies[m_part];
    uint32_t k[3];
    float s, t;
    Vector2 beyond;
    const int tri = Spot(u, v, k, s, t, beyond);
    const auto& P = fb.GetPositions();
    const auto& N = fb.GetNormals();
    Vector3 at = P[k[0]] * (1.f - s - t) + P[k[1]] * s + P[k[2]] * t;
    const Matrix3 own = Own(P);
    const Vector3 out = own * m_own_n;
    Vector3 n = (N[k[0]] * (1.f - s - t) + N[k[1]] * s + N[k[2]] * t).normalisedCopy() * static_cast<float>(m_flip[tri]);
    if (n.dotProduct(out) < 0.7f) n = out;                  // the edge of the glass, seen from the side
    const Vector3 way = own * (m_own_u * beyond.x + m_own_v * beyond.y);
    at += way - out * (way.dotProduct(n) / n.dotProduct(out));
    pos = fb.GetFrameOrigin() + fb.GetFrameBasis() * at;
    normal = (fb.GetFrameBasis() * n).normalisedCopy();
}

Vector3 Windscreen::Mounted(const Actor& a, const Mount& m) const
{
    const auto& fb = a.ar_flexbodies[m_part];
    uint32_t k[3];
    float s, t;
    Vector2 beyond;                                         // part of the way to what is mounted
    Spot(m.u, m.v, k, s, t, beyond);
    const auto& P = fb.GetPositions();
    return fb.GetFrameOrigin() + fb.GetFrameBasis() * (P[k[0]] * (1.f - s - t) + P[k[1]] * s + P[k[2]] * t + Own(P) * m.off);
}

void Windscreen::Poses(const Actor& a, std::vector<Vector3>& out) const
{
    out.clear();
    if (m_part >= static_cast<int>(a.ar_flexbodies.size()) || a.ar_flexbodies[m_part].GetPositions().empty()) return;
    const float s = Stroke(m_phase);
    for (const Wiper& w : m_wipers)
    {
        Vector3 p, n;
        Glass(a, w.mount.u, w.mount.v, p, n);
        const Vector3 pivot = Mounted(a, w.mount);
        out.push_back(pivot);
        out.push_back(n);
        const float angle = (w.def.park + w.def.sweep * s) * RAD, lean = angle + w.def.tilt * RAD;
        const float x = w.u + std::cos(angle) * w.def.arm, y = w.v + std::sin(angle) * w.def.arm;
        std::vector<Vector3> normals;
        for (int i = 0; i < POINTS; ++i)
        {
            const float t = (static_cast<float>(i) / (POINTS - 1) - 0.5f) * w.def.blade;
            Glass(a, x + std::cos(lean) * t, y + std::sin(lean) * t, p, n);
            out.push_back(p - pivot);
            normals.push_back(n);
        }
        out.insert(out.end(), normals.begin(), normals.end());
    }
}

void Windscreen::Jets(const Actor& a, float speed, std::vector<Vector3>& out) const
{
    out.clear();
    if (m_part >= static_cast<int>(a.ar_flexbodies.size()) || a.ar_flexbodies[m_part].GetPositions().empty()) return;
    for (size_t i = 0; i < m_nozzles.size(); ++i)
    {
        out.push_back(Mounted(a, m_nozzles[i]));
        const float press = std::clamp(1.f - speed / 60.f, 0.45f, 1.f) * (0.35f + 0.65f * m_spray);
        Vector3 p, n;
        Glass(a, m_hits[i].x, m_hits[i].y * press, p, n);
        out.push_back(p);
    }
}

void Windscreen::Clean()
{
    for (auto* f : { &m_water, &m_mud, &m_snow, &m_film }) std::fill(f->begin(), f->end(), 0.f);
    std::fill(m_box.begin(), m_box.end(), 0.f);
    std::fill(m_box_wet.begin(), m_box_wet.end(), 0.f);
    m_box_side = 0.f;
    m_box_rev = 0;
    m_box_known = true;
    m_busy = false;
    m_side = 0.f;
    m_wash_wet = 0.f;
    ++m_jumps;
    Changed();
}

/// The same number never means two different pictures, whichever windscreen they are of.
void Windscreen::Changed()
{
    static std::atomic<uint32_t> last{ 1 };
    m_revision = ++last;
}

/// The mud and the splashes that the body gets land on its glass too. Only what comes on counts: what the wipers took stays off.
void Windscreen::TakeMud(const Actor& a)
{
    const BodyDirt* d = a.ar_dirt.get();
    const uint32_t rev = d ? d->Revision() : 0;
    if (rev == m_box_rev) return;
    m_box_rev = rev;
    float more[MX * MY], keep[MX * MY], splash[MX * MY], most = 0.f, least = 1.f, drops = 0.f;
    for (int j = 0; j < MY; ++j)
        for (int i = 0; i < MX; ++i)
        {
            const Vector3 at = m_center + m_u * ((static_cast<float>(i) / (MX - 1) - 0.5f) * m_w) + m_v * ((static_cast<float>(j) / (MY - 1) - 0.5f) * m_h);
            const float now = d && rev ? d->MudAt(at) : 0.f;
            float& had = m_box[j * MX + i];
            const float add = more[j * MX + i] = std::max(0.f, now - had), left = keep[j * MX + i] = had > 0.01f && now < had ? now / had : 1.f;
            most = std::max(most, add);
            least = std::min(least, left);
            had = now;
            const float wet = d && rev ? d->WetAt(at) : 0.f;
            drops = std::max(drops, splash[j * MX + i] = std::max(0.f, wet - m_box_wet[j * MX + i]));
            m_box_wet[j * MX + i] = wet;
        }
    float side = 0.f;
    if (d && rev)
        for (float z : { -0.5f, 0.5f })
            for (float x : { 0.9f, 1.4f }) side = std::max(side, d->WetAt(Vector3(m_center.x - x, m_center.y, m_center.z + z * (m_w + 0.25f))));
    const float beside = side - m_box_side;
    m_box_side = side;
    const bool known = m_box_known;
    m_box_known = true;
    if (known && beside > 0.02f) m_side = std::max(m_side, std::min(1.f, side));
    if (!known || (most <= 0.f && least >= 1.f && drops <= 0.f)) return;
    if (most > 0.02f || least < 0.9f || drops > 0.02f) ++m_jumps;
    m_busy = true;
    for (uint16_t q : m_list)
    {
        const float x = (q % W + 0.5f) / W * (MX - 1), y = (q / W + 0.5f) / H * (MY - 1);
        const int i = std::min(MX - 2, static_cast<int>(x)), j = std::min(MY - 2, static_cast<int>(y));
        const float s = x - i, t = y - j;
        const auto mix = [&](const float* f) {
            return (f[j * MX + i] * (1 - s) + f[j * MX + i + 1] * s) * (1 - t) + (f[(j + 1) * MX + i] * (1 - s) + f[(j + 1) * MX + i + 1] * s) * t;
        };
        m_mud[q] = std::clamp(m_mud[q] * mix(keep) + mix(more), 0.f, 1.f);
        // It comes in gouts, not as an even rain.
        if (drops > 0.f) m_water[q] = std::min(1.f, m_water[q] + mix(splash) * (0.45f + 1.1f * Hash((q % W / 5u) * 73u + (q / W / 4u) * 1931u + m_jumps * 977u)));
    }
}

/// What is not on the map of the pane: drops that run, and the other windows.
void Windscreen::Run(const Air& air, float dt)
{
    m_flow = std::fmod(m_flow + dt * std::clamp((15.f - air.speed) * 0.030f, -0.60f, 0.12f), 1000.f);
    if (air.under) m_side = 1.f;
    else if (air.rain > 0.f) m_side += (std::min(1.f, 0.25f + air.rain) - m_side) * std::min(1.f, dt * (0.05f + 0.25f * air.rain));
    else m_side = std::max(0.f, m_side - dt * 0.011f * (1.f + air.speed / 9.f));
}

void Windscreen::Fall(const Air& air, float dt)
{
    if (air.under)
    {
        for (uint16_t q : m_list) { m_water[q] = 1.f; m_mud[q] = std::max(0.f, m_mud[q] - 0.6f * dt); m_snow[q] = m_film[q] = 0.f; }
        m_busy = true;
        return;
    }
    const float hits = air.rain * (0.22f + 0.55f * air.rain) * (1.f + air.speed / 22.f) * dt;
    const float blown = 0.30f * std::clamp((air.speed - 20.f) / 15.f, 0.f, 1.f) * dt;
    const float dries = air.rain > 0.f ? 0.f : 0.013f * (1.f + air.speed / 8.f) * dt;
    const float settle = air.snow * 0.045f * std::clamp(1.f - air.speed / 14.f, 0.22f, 1.f) * dt;
    const float melts = (0.0015f + (air.snow > 0.f ? 0.f : 0.004f)) * dt;
    const float rinse = air.rain * 0.012f * dt;
    const float gone = 1.3f * dt;
    m_wash_wet = std::max(0.f, m_wash_wet - 0.22f * dt);
    bool any = m_wash_wet > 0.005f;
    for (uint16_t q : m_list)
    {
        float& w = m_water[q];
        w += hits * (1.f - w * 0.5f);
        w -= dries + blown * w;
        w = std::clamp(w, 0.f, 1.f);
        float& s = m_snow[q];
        if (settle > 0.f || s > 0.f)
        {
            s = std::clamp(s + settle * (1.f - 0.6f * s) - melts - hits * 0.25f, 0.f, 1.f);
            if (settle > 0.f) w = std::min(0.35f, w + settle * 0.5f);
        }
        float& m = m_mud[q];
        if (m > 0.f) m = std::max(0.f, m - rinse * (0.4f + 0.6f * w));
        float& f = m_film[q];
        if (f > 0.f) f = std::max(0.f, f - gone * (0.35f + 0.65f * f));
        any |= w > 0.002f || s > 0.002f || m > 0.002f || f > 0.002f;
    }
    m_busy = any;
}

/// Only the blades, for traffic: nobody looks through its glass.
void Windscreen::Swing(float dt)
{
    m_moving = m_mode != OFF || m_phase > 0.f;
    if (!m_moving) return;
    m_phase += (m_mode == FAST ? QUICK : STEADY) * std::min(dt, 0.1f);
    if (m_phase >= 1.f) m_phase = m_mode != OFF ? m_phase - 1.f : 0.f;
}

/// The blades went from one share of their stroke to another: exactly these cells are wiped.
void Windscreen::Sweep(float from, float to, float dt)
{
    const float lo = std::min(from, to), hi = std::max(from, to);
    const bool hasWasher = HasWasher();
    float wet = 0.f;
    int n = 0;
    for (const Wiper& w : m_wipers)
    {
        const float half = 0.004f / std::max(0.1f, w.def.arm) / std::fabs(w.def.sweep * RAD);
        auto it = std::lower_bound(w.reach.begin(), w.reach.end(), lo - half, [](const Reach& r, float v) { return r.at < v; });
        float bladeMud = 0.f;
        for (; it != w.reach.end() && it->at <= hi + half; ++it)
        {
            const uint16_t q = it->cell;
            // Real liquid water (washer fluid, rain, or heavy splash) — NEVER count dry smeared m_film as water!
            const float washFluid = std::min(1.f, m_water[q] * 1.15f + m_wash_wet * 0.95f + (m_air.rain > 0.06f ? m_air.rain * 1.25f : 0.f));
            const float moist = std::min(1.f, std::max(washFluid, m_water[q] * 1.4f + m_film[q] * 0.25f));
            wet += washFluid; ++n;
            // Old rubber leaves the same fine lines every time.
            const float line = Hash(static_cast<uint32_t>(it->along * 90.f) + static_cast<uint32_t>(w.def.arm * 1000.f) * 131u);
            const float leaves = line > 0.93f ? 0.16f : 0.f;
            // Wetting from washer fluid or rain washes mud clean; dry wipers only smear mud into streaks!
            const bool wetWash = (!hasWasher) || (m_wash_wet > 0.08f) || (m_air.rain > 0.08f) || (m_water[q] > 0.32f);
            if (wetWash)
            {
                const float washPow = std::clamp(washFluid * 1.35f, 0.30f, 1.0f);
                const float stays = (0.05f + 0.18f * line) * (1.25f - 0.85f * washPow);
                m_film[q] = std::max(m_film[q] * 0.45f, std::min(0.75f, washFluid * 0.55f));
                m_mud[q] = m_mud[q] < 0.02f ? 0.f : m_mud[q] * stays;
                bladeMud *= 0.2f;
            }
            else
            {
                // Dry wiper over mud: barely removes anything, smears dirt along the arc and leaves hazy streaks!
                const float prevMud = m_mud[q];
                bladeMud = std::max(bladeMud * 0.88f, prevMud * 0.42f);
                const float stays = 0.93f + 0.06f * line;
                const float smeared = std::max(prevMud * stays, bladeMud * (0.28f + 0.22f * line));
                m_mud[q] = smeared < 0.015f ? 0.f : std::min(1.f, smeared);
                m_film[q] = std::max(m_film[q] * 0.65f, std::min(0.85f, m_mud[q] * (0.42f + 0.40f * line) + moist * 0.25f));
            }
            m_snow[q] *= m_snow[q] > 0.75f ? 0.25f : 0.04f;
            m_water[q] = std::min(m_water[q], leaves);
        }
    }
    // What a blade pushes ahead stays where it turns round.
    for (const Wiper& w : m_wipers)
        for (int end = 0; end < 2; ++end)
        {
            if (end == 0 ? !(from > to && lo < 0.02f) : !(to > from && hi > 0.98f)) continue;
            const float beyond = (end ? 1.f : -1.f) * (w.def.sweep > 0.f ? 1.f : -1.f) * 0.035f;
            const float angle = (w.def.park + w.def.sweep * (end ? 1.f : 0.f)) * RAD + beyond, lean = angle + w.def.tilt * RAD;
            for (int i = 0; i <= 48; ++i)
            {
                const float r = (i / 48.f - 0.5f) * w.def.blade;
                const int x = static_cast<int>((w.u + std::cos(angle) * w.def.arm + std::cos(lean) * r) / m_w * W);
                const int y = static_cast<int>((w.v + std::sin(angle) * w.def.arm + std::sin(lean) * r) / m_h * H);
                if (x < 0 || y < 0 || x >= W || y >= H) continue;
                const size_t q = static_cast<size_t>(y) * W + x;
                if (!m_on[q]) continue;
                if (m_air.rain > 0.f || m_spray > 0.f) m_water[q] = std::min(1.f, m_water[q] + 0.5f);
                if (m_air.snow > 0.f) m_snow[q] = std::min(1.f, m_snow[q] + 0.35f);
            }
        }
    if (n > 0) m_scrape += (std::clamp(1.f - 2.2f * wet / n, 0.f, 1.f) - m_scrape) * std::min(1.f, dt * 8.f);
    m_busy = true;
}

void Windscreen::Squirt(float dt)
{
    if (m_spray <= 0.02f) return;
    m_wash_wet = std::min(1.f, m_wash_wet + 2.6f * m_spray * dt);
    const float press = std::clamp(1.f - m_air.speed / 60.f, 0.45f, 1.f) * (0.35f + 0.65f * m_spray);
    for (size_t k = 0; k < m_hits.size(); ++k)
    {
        const float cx = m_hits[k].x, cy = m_hits[k].y * press;
        for (uint16_t q : m_list)
        {
            const float x = (q % W + 0.5f) / W * m_w - cx, y = (q / W + 0.5f) / H * m_h - cy;
            // A fan where it hits, and what runs down from there
            float d = std::exp(-(x * x / 0.018f + y * y / 0.006f));
            if (y < 0.f) d = std::max(d, std::exp(-x * x / 0.012f) * std::exp(y * 2.6f) * 0.75f);
            if (d < 0.05f) continue;
            m_water[q] = std::min(1.f, m_water[q] + d * 3.2f * m_spray * dt);
            m_film[q] = std::min(1.f, m_film[q] + d * 3.0f * m_spray * dt);
            m_mud[q] *= 1.f - std::min(0.5f, d * 0.35f * m_spray * dt);
            m_snow[q] *= 1.f - std::min(0.9f, d * 1.8f * m_spray * dt);
        }
    }
    m_busy = true;
}

void Windscreen::Step(const Actor& a, const Air& air, bool power, float dt)
{
    dt = std::min(dt, 0.1f);
    m_air = air;
    if (air.rain > 0.f || air.under || m_side > 0.f || m_busy) Run(air, dt);
    // Washer
    const bool pumping = m_spray_left > 0.f && power && !m_nozzles.empty();
    if (pumping) { m_spray_left -= dt; m_strokes = 3; }
    else m_spray_left = 0.f;
    m_spray += ((pumping ? 1.f : 0.f) - m_spray) * std::min(1.f, dt * (pumping ? 14.f : 9.f));
    if (!pumping && m_spray < 0.02f) m_spray = 0.f;

    // Motor: a stroke that has begun is finished, unless the ignition goes.
    const float before = m_phase;
    m_moving = false;
    if (power && !m_wipers.empty())
    {
        bool go = m_phase > 0.f || m_mode >= SLOW || (m_strokes > 0 && (m_spray > 0.6f || !pumping));
        if (!go && m_mode == PAUSES)
        {
            m_wait -= dt;
            go = m_wait <= 0.f;
        }
        if (go)
        {
            const float rate = m_mode == FAST ? QUICK : STEADY;
            m_phase += rate * dt;
            m_moving = true;
            if (m_phase >= 1.f)
            {
                if (m_strokes > 0 && !pumping) --m_strokes;
                m_wait = 9.f - 7.f * std::clamp(air.rain * 1.3f + air.snow * 0.8f, 0.f, 1.f);
                m_phase = m_mode >= SLOW || m_strokes > 0 ? m_phase - 1.f : 0.f;
            }
        }
    }
    m_since_box += dt;
    if (m_since_box > 0.1f)
    {
        m_since_box = 0.f;
        TakeMud(a);
    }
    if (air.rain <= 0.f && air.snow <= 0.f && !air.under && !m_moving && m_spray <= 0.f && !m_busy) { m_since_fall = 0.f; return; }
    // The drops need no more than thirty pictures a second, the blades every step.
    m_since_fall += dt;
    if (m_since_fall > 0.03f) { Fall(air, m_since_fall); m_since_fall = 0.f; Changed(); }
    if (m_spray > 0.02f) Squirt(dt);
    if (m_moving) { Turn(before, dt); Changed(); }
}

void Windscreen::Turn(float before, float dt)
{
    const float from = Stroke(before), to = Stroke(m_phase);
    if (m_phase < before) { Sweep(from, 0.f, dt); Sweep(0.f, to, dt); }
    else if (before < 0.5f && m_phase > 0.5f) { Sweep(from, 1.f, dt); Sweep(1.f, to, dt); }
    else Sweep(from, to, dt);
}

void Windscreen::Follow(const Moment& m, float dt)
{
    m_air = { m.rain, m.snow, m.speed, m.under };
    m_flow = m.flow;
    m_side = m.side;
    m_spray = m.spray;
    m_mode = m.mode;
    const float before = m_phase;
    m_phase = m.phase;
    m_moving = before != m_phase;
    if (dt <= 0.f || (m.idle && !m_busy && !m_moving)) return;
    Fall(m_air, dt);
    Squirt(dt);
    if (m_moving) Turn(before, dt);
    Changed();
}

void Windscreen::Bytes(uint8_t* out) const
{
    const auto byte = [](float v) { return static_cast<uint8_t>(std::clamp(v, 0.f, 1.f) * 255.f + 0.5f); };
    for (size_t q = 0; q < static_cast<size_t>(W) * H; ++q)
    {
        out[4 * q] = byte(m_water[q]); out[4 * q + 1] = byte(m_mud[q]);
        out[4 * q + 2] = byte(m_snow[q]); out[4 * q + 3] = byte(m_film[q]);
    }
}

std::shared_ptr<const Windscreen::Picture> Windscreen::Keep()
{
    if (m_kept && m_kept_rev == m_revision) return m_kept;
    auto p = std::make_shared<Picture>();
    static std::atomic<uint32_t> ids{ 0 };
    p->id = ++ids;
    p->cells.resize(static_cast<size_t>(W) * H * 4);
    Bytes(p->cells.data());
    m_kept = p;
    m_kept_rev = m_revision;
    return p;
}

void Windscreen::Restore(const Picture* p)
{
    if (!p || p->cells.size() != static_cast<size_t>(W) * H * 4) { Clean(); return; }
    for (size_t q = 0; q < static_cast<size_t>(W) * H; ++q)
    {
        m_water[q] = p->cells[4 * q] / 255.f; m_mud[q] = p->cells[4 * q + 1] / 255.f;
        m_snow[q] = p->cells[4 * q + 2] / 255.f; m_film[q] = p->cells[4 * q + 3] / 255.f;
    }
    m_busy = true;
    m_box_known = false;
    ++m_jumps;
    Changed();
}

float Windscreen::Coverage() const
{
    int n = 0;
    for (uint16_t q : m_list) n += m_reached[q];
    return m_list.empty() ? 0.f : static_cast<float>(n) / m_list.size();
}

void Windscreen::Mask(uint8_t* cells) const
{
    for (size_t q = 0; q < static_cast<size_t>(W) * H; ++q) cells[q] = m_on[q] ? 1 + m_reached[q] : 0;
}

void Windscreen::InFile(const Actor& a, Vector3 out[4]) const
{
    BodyDirt::Pose rest;
    BodyDirt::RestPose(a, rest);
    const auto turn = [&rest](const Vector3& v) { return rest.along * v.x + rest.up * v.y + rest.side * v.z; };
    out[0] = rest.center + turn(m_center - m_u * (m_w * 0.5f) - m_v * (m_h * 0.5f)) - FileShift(a);
    out[1] = turn(m_u); out[2] = turn(m_v); out[3] = turn(m_n);
}

float Windscreen::Mean(int channel, bool reached) const
{
    const std::vector<float>& f = channel == 0 ? m_water : channel == 1 ? m_mud : channel == 2 ? m_snow : m_film;
    float sum = 0.f;
    int n = 0;
    for (uint16_t q : m_list) if ((m_reached[q] != 0) == reached) { sum += f[q]; ++n; }
    return n ? sum / n : 0.f;
}

} // namespace RoR
