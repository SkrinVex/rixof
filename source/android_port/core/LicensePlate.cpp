#include "LicensePlate.h"

#include "Collisions.h"
#include "RoRActor.h"
#include "RoRDummy.h"

#include <algorithm>
#include <array>
#include <cmath>
#include <random>

namespace RoR {

using namespace Ogre;

namespace {

constexpr int NX = 8, NY = 2;           // cells of the sheet
constexpr int COLS = 13, ROWS = 9;      // probes under it
constexpr float STEP = 0.02f, REACH = 1.7f, THICK = 0.006f, NOTHING = -1e9f;

std::vector<Vector3> RestVertices(const Actor& a, const FlexBodyInstance& fb)
{
    const auto& rest = a.ar_initial_node_positions;
    std::vector<Vector3> out;
    out.reserve(fb.GetLocators().size());
    for (const FlexLocator& l : fb.GetLocators())
    {
        const Vector3 x = rest[l.nx] - rest[l.ref], y = rest[l.ny] - rest[l.ref];
        out.push_back(rest[l.ref] + x * l.coords.x + y * l.coords.y + x.crossProduct(y).normalisedCopy() * l.coords.z);
    }
    return out;
}

bool Finite(const Vector3& v) { return std::isfinite(v.x) && std::isfinite(v.y) && std::isfinite(v.z); }

struct Tri { Vector3 a, b, c; int part; };      // x to the side, y up, z out of the car
struct Hit { float depth = NOTHING; int part = -1; };

void Probe(const Tri& t, float x, float y, Hit& hit)
{
    const float det = (t.b.x - t.a.x) * (t.c.y - t.a.y) - (t.c.x - t.a.x) * (t.b.y - t.a.y);
    if (std::fabs(det) < 1e-9f) return;
    const float u = ((x - t.a.x) * (t.c.y - t.a.y) - (t.c.x - t.a.x) * (y - t.a.y)) / det;
    const float v = ((t.b.x - t.a.x) * (y - t.a.y) - (x - t.a.x) * (t.b.y - t.a.y)) / det;
    if (u < -1e-4f || v < -1e-4f || u + v > 1.0002f) return;
    const float z = t.a.z + (t.b.z - t.a.z) * u + (t.c.z - t.a.z) * v;
    if (z > hit.depth) { hit.depth = z; hit.part = t.part; }
}

struct Fit { float depth = 0, slope = 0, gap = 0, miss = 1; int host = -1; };

/// The sheet that touches the surface under the probes: depth + slope * y. A real plate is flat.
Fit FitSheet(const std::array<Hit, COLS * ROWS>& p, float h)
{
    Fit f;
    float top = NOTHING;
    for (const Hit& k : p) top = std::max(top, k.depth);
    if (top == NOTHING) return f;
    const auto y_of = [h](int j) { return h * (float(j) / (ROWS - 1) - 0.5f); };
    const auto good = [&](const Hit& k) { return k.depth > top - 0.16f; };
    int n = 0;
    float sy = 0, sz = 0, syy = 0, syz = 0;
    std::array<int, COLS * ROWS> parts{};
    for (int j = 0; j < ROWS; ++j)
        for (int i = 0; i < COLS; ++i)
        {
            const Hit& k = p[j * COLS + i];
            if (!good(k)) continue;
            parts[n++] = k.part;
        }
    f.miss = 1.0f - float(n) / (COLS * ROWS);
    // It lies on what stands out most in every row: a recess behind it says nothing about its lean.
    int rows = 0;
    for (int j = 0; j < ROWS; ++j)
    {
        float z = NOTHING;
        for (int i = 0; i < COLS; ++i) z = std::max(z, p[j * COLS + i].depth);
        if (z <= top - 0.16f) continue;
        const float y = y_of(j);
        sy += y; sz += z; syy += y * y; syz += y * z; ++rows;
    }
    const float den = rows * syy - sy * sy;
    f.slope = den > 1e-7f ? Math::Clamp((rows * syz - sy * sz) / den, -0.7f, 0.22f) : 0.0f;      // hardly downwards: nobody could read it
    f.depth = NOTHING;
    for (int j = 0; j < ROWS; ++j)
        for (int i = 0; i < COLS; ++i)
            if (good(p[j * COLS + i]))
                f.depth = std::max(f.depth, p[j * COLS + i].depth - f.slope * y_of(j));
    for (int j = 0; j < ROWS; ++j)
        for (int i = 0; i < COLS; ++i)
            if (good(p[j * COLS + i]))
                f.gap += (f.depth + f.slope * y_of(j) - p[j * COLS + i].depth) / n;
    // It hangs on the part most of it covers.
    int most = 0;
    for (int i = 0; i < n; ++i)
    {
        const int c = int(std::count(parts.begin(), parts.begin() + n, parts[i]));
        if (c > most) { most = c; f.host = parts[i]; }
    }
    return f;
}

} // namespace

bool LicensePlate::Place(const Actor& a, const PlateRequest& req)
{
    m_host = -1;
    m_revision = ~0ull;
    const auto& rest = a.ar_initial_node_positions;
    if (a.ar_num_cameras <= 0 || int(rest.size()) < a.ar_num_nodes || a.ar_num_nodes <= 0) return false;
    const int p = a.ar_camera_node_pos[0], b = a.ar_camera_node_dir[0];
    if (p < 0 || b < 0 || p >= a.ar_num_nodes || b >= a.ar_num_nodes) return false;
    Vector3 out(rest[p].x - rest[b].x, 0.0f, rest[p].z - rest[b].z);
    if (out.squaredLength() < 1e-6f) return false;
    out.normalise();
    if (req.rear) out = -out;
    const Vector3 up = Vector3::UNIT_Y, side = up.crossProduct(out);      // to the right for somebody who looks at the plate
    const auto to_view = [&](const Vector3& v) { return Vector3(v.dotProduct(side), v.y, v.dotProduct(out)); };
    const auto from_view = [&](const Vector3& v) { return side * v.x + up * v.y + out * v.z; };
    const auto has = [](const std::vector<int>& list, int i) { return std::find(list.begin(), list.end(), i) != list.end(); };

    float ground = 1e9f, left = 1e9f, right = -1e9f, front = -1e9f, back = 1e9f;
    for (int i = 0; i < a.ar_num_nodes; ++i) ground = std::min(ground, rest[i].y);
    std::vector<Tri> tris;
    bool fixed = req.fixed;
    Vector3 at = to_view(req.at);
    std::vector<std::pair<Vector3, int>> authored;
    for (int i = 0; i < int(a.ar_flexbodies.size()); ++i)
    {
        const auto& fb = a.ar_flexbodies[i];
        const bool old = has(req.old, i);
        if (fb.GetWheelIndex() >= 0 || (has(req.skip, i) && !old)) continue;
        auto v = RestVertices(a, fb);
        for (Vector3& q : v)
        {
            q = to_view(q);
            if (!Finite(q)) q = Vector3(0.0f, -1e6f, 0.0f);
        }
        if (old)
        {
            Vector3 lo(1e9f, 1e9f, 1e9f), hi(-1e9f, -1e9f, -1e9f);
            for (const Vector3& q : v) { lo.makeFloor(q); hi.makeCeil(q); }
            if (!v.empty()) authored.push_back({ (lo + hi) * 0.5f, i });
            continue;
        }
        for (const Vector3& q : v)
        {
            if (q.y < -1e5f) continue;
            left = std::min(left, q.x); right = std::max(right, q.x);
            back = std::min(back, q.z); front = std::max(front, q.z);
        }
        const auto& idx = fb.GetIndices();
        for (size_t k = 0; k + 2 < idx.size(); k += 3)
            if (idx[k] < v.size() && idx[k + 1] < v.size() && idx[k + 2] < v.size())
                tris.push_back({ v[idx[k]], v[idx[k + 1]], v[idx[k + 2]], i });
    }
    if (tris.empty()) return false;
    if (!fixed)
        for (const auto& [c, i] : authored)
            if (c.z > (front + back) * 0.5f) { at = c; fixed = true; }
    const float mid = fixed ? at.x : (left + right) * 0.5f;
    const float cx = mid + Math::Clamp(req.side, -0.8f, 0.8f);
    const float w = Math::Clamp(req.width, 0.1f, 0.8f), h = Math::Clamp(req.height, 0.05f, 0.4f);
    // Only what lies in the band the plate can stand in, in the nearer half of the car.
    tris.erase(std::remove_if(tris.begin(), tris.end(), [&](const Tri& t) {
        return std::max({ t.a.x, t.b.x, t.c.x }) < cx - w || std::min({ t.a.x, t.b.x, t.c.x }) > cx + w ||
            std::max({ t.a.z, t.b.z, t.c.z }) < (front + back) * 0.5f || std::max({ t.a.y, t.b.y, t.c.y }) < ground;
    }), tris.end());

    float cy = at.y;
    if (!fixed)
    {
        const int rows = int(REACH / STEP);
        std::vector<Hit> map(size_t(rows) * COLS);
        for (const Tri& t : tris)
        {
            const int j0 = std::max(0, int((std::min({ t.a.y, t.b.y, t.c.y }) - ground) / STEP));
            const int j1 = std::min(rows - 1, int((std::max({ t.a.y, t.b.y, t.c.y }) - ground) / STEP) + 1);
            for (int j = j0; j <= j1; ++j)
                for (int i = 0; i < COLS; ++i)
                    Probe(t, mid + w * (float(i) / (COLS - 1) - 0.5f), ground + j * STEP, map[size_t(j) * COLS + i]);
        }
        float outermost = NOTHING;
        for (const Hit& k : map) outermost = std::max(outermost, k.depth);
        if (outermost == NOTHING) return false;
        const float want = req.rear ? 0.62f : 0.42f, half = h * 0.5f;
        float best = 1e9f;
        for (int j = int((0.18f + half) / STEP); (j * STEP + half) < REACH - STEP; ++j)
        {
            std::array<Hit, COLS * ROWS> probes;
            for (int r = 0; r < ROWS; ++r)
            {
                const int row = j + int(std::lround(h * (float(r) / (ROWS - 1) - 0.5f) / STEP));
                for (int i = 0; i < COLS; ++i) probes[size_t(r) * COLS + i] = map[size_t(std::clamp(row, 0, rows - 1)) * COLS + i];
            }
            const Fit f = FitSheet(probes, h);
            if (f.host < 0 || f.miss > 0.5f) continue;
            const float cost = f.gap * 9.0f + f.miss * 1.6f + std::fabs(f.slope) * 0.3f + std::fabs(j * STEP - want) * 0.7f
                + std::max(0.0f, outermost - f.depth) * 1.2f;
            if (cost < best) { best = cost; cy = ground + j * STEP; }
        }
        if (best >= 1e9f) return false;
    }
    cy += Math::Clamp(req.up, -0.8f, 0.8f);

    std::array<Hit, COLS * ROWS> probes;
    for (const Tri& t : tris)
        for (int j = 0; j < ROWS; ++j)
            for (int i = 0; i < COLS; ++i)
                Probe(t, cx + w * (float(i) / (COLS - 1) - 0.5f), cy + h * (float(j) / (ROWS - 1) - 0.5f), probes[size_t(j) * COLS + i]);
    const Fit f = FitSheet(probes, h);
    if (f.host < 0) return false;
    m_gap = f.gap;

    // The sheet: a front face and a rim round it, so that it does not look like paper from the side.
    const float angle = std::atan(f.slope) - Math::Clamp(req.tilt, -45.0f, 45.0f) * 0.0174533f;
    // Tilted by hand it turns about its middle: far enough out for both edges.
    const float lift = 0.003f + THICK + std::fabs(std::tan(angle) - f.slope) * h * 0.5f;
    const float c = std::cos(angle), s = std::sin(angle);
    const auto point = [&](float x, float y, float d) {
        return from_view(Vector3(cx + x, cy + y * c + d * s * -1.0f, f.depth + lift + y * s + d * c));
    };
    m_rest.clear(); m_uv.clear(); m_index.clear();
    for (int j = 0; j <= NY; ++j)
        for (int i = 0; i <= NX; ++i)
        {
            const float u = float(i) / NX, v = float(j) / NY;
            m_rest.push_back(point(w * (u - 0.5f), h * (v - 0.5f), 0.0f));
            m_uv.push_back(Vector2(u, 1.0f - v));
        }
    const auto id = [](int i, int j) { return uint32_t(j * (NX + 1) + i); };
    const auto quad = [&](uint32_t q0, uint32_t q1, uint32_t q2, uint32_t q3) {      // anticlockwise as seen from outside
        for (uint32_t q : { q0, q1, q2, q0, q2, q3 }) m_index.push_back(q);
    };
    for (int j = 0; j < NY; ++j)
        for (int i = 0; i < NX; ++i) quad(id(i, j), id(i + 1, j), id(i + 1, j + 1), id(i, j + 1));
    std::vector<uint32_t> rim;
    for (int i = 0; i < NX; ++i) rim.push_back(id(i, 0));
    for (int j = 0; j < NY; ++j) rim.push_back(id(NX, j));
    for (int i = NX; i > 0; --i) rim.push_back(id(i, NY));
    for (int j = NY; j > 0; --j) rim.push_back(id(0, j));
    const uint32_t first = uint32_t(m_rest.size());
    const Vector3 inward = from_view(Vector3(0.0f, s, -c)) * (THICK + 0.004f);
    for (int ring = 0; ring < 2; ++ring)
        for (uint32_t r : rim)
        {
            m_rest.push_back(m_rest[r] + (ring ? inward : Vector3::ZERO));
            m_uv.push_back(m_uv[r]);
        }
    const uint32_t n = uint32_t(rim.size());
    for (uint32_t k = 0; k < n; ++k) quad(first + n + k, first + n + (k + 1) % n, first + (k + 1) % n, first + k);

    // The back, plain metal: seen once it lies face down.
    const uint32_t behind = uint32_t(m_rest.size());
    for (uint32_t i = 0; i < uint32_t((NX + 1) * (NY + 1)); ++i)
    {
        m_rest.push_back(m_rest[i] + inward * 0.5f);
        m_uv.push_back(Vector2(0.5f, 0.07f));
    }
    for (int j = 0; j < NY; ++j)
        for (int i = 0; i < NX; ++i) quad(behind + id(i, j), behind + id(i, j + 1), behind + id(i + 1, j + 1), behind + id(i + 1, j));

    // What it follows.
    const auto host = RestVertices(a, a.ar_flexbodies[f.host]);
    m_center = point(0.0f, 0.0f, 0.0f);
    std::vector<std::pair<float, uint32_t>> order;
    for (uint32_t i = 0; i < host.size(); ++i)
    {
        const Vector3 q = to_view(host[i]) - to_view(m_center);
        const float dx = std::max(0.0f, std::fabs(q.x) - w * 0.5f), dy = std::max(0.0f, std::fabs(q.y) - h * 0.5f);
        const float dz = std::max(0.0f, std::fabs(q.z) - 0.04f);
        if (Finite(host[i])) order.push_back({ dx * dx + dy * dy + dz * dz * 4.0f, i });
    }
    std::sort(order.begin(), order.end());
    size_t take = 0;
    while (take < order.size() && (take < 24 || order[take].first < 0.0064f)) ++take;
    if (take < 4) return false;
    const size_t stride = std::max<size_t>(1, take / 120);
    m_near.clear(); m_near_rest.clear();
    m_middle = Vector3::ZERO;
    for (size_t i = 0; i < take; i += stride)
    {
        m_near.push_back(order[i].second);
        m_near_rest.push_back(host[order[i].second]);
        m_middle += m_near_rest.back();
    }
    m_middle /= float(m_near.size());
    m_weight.assign(m_rest.size() * m_near.size(), 0.0f);
    for (size_t i = 0; i < m_rest.size(); ++i)
    {
        float sum = 0.0f;
        for (size_t k = 0; k < m_near.size(); ++k)
            sum += m_weight[i * m_near.size() + k] = std::exp(-m_rest[i].squaredDistance(m_near_rest[k]) / 0.02f) + 1e-6f;
        for (size_t k = 0; k < m_near.size(); ++k) m_weight[i * m_near.size() + k] /= sum;
    }
    // The metal right under it, which must not come through when the panel is dented.
    m_out = from_view(Vector3(0.0f, -s, c));
    m_under.clear();
    const auto under = [&](const Vector3& q, Under k) {
        const float y = (q.y - cy) / std::max(c, 0.5f);
        k.u = Math::Clamp((q.x - cx) / w + 0.5f, 0.0f, 1.0f);
        k.v = Math::Clamp(y / h + 0.5f, 0.0f, 1.0f);
        k.rest = (from_view(q) - point(w * (k.u - 0.5f), h * (k.v - 0.5f), 0.0f)).dotProduct(m_out);
        k.at = from_view(q) - m_center - m_out * k.rest;
        if (k.rest < 0.0f && k.rest > (k.part == f.host ? -0.12f : -0.04f)) m_under.push_back(k);
    };
    m_parts = { f.host };
    std::array<Hit, COLS * ROWS> top;
    std::array<Under, COLS * ROWS> spot;
    for (int part = 0; part < int(a.ar_flexbodies.size()); ++part)
    {
        const auto& fb = a.ar_flexbodies[part];
        if (fb.GetWheelIndex() >= 0 || has(req.skip, part) || has(req.old, part)) continue;
        std::vector<Vector3> seen = RestVertices(a, fb);
        for (Vector3& q : seen) q = Finite(q) ? to_view(q) : Vector3(1e6f, 0.0f, 0.0f);
        for (size_t i = 0; i < seen.size(); ++i)
        {
            const uint32_t v = uint32_t(i);
            if (std::fabs(seen[i].x - cx) < w * 0.5f && std::fabs(seen[i].y - cy) < h * 0.5f)
                under(seen[i], { part, { v, v, v }, { 1.0f, 0.0f, 0.0f } });
        }
        const auto& idx = fb.GetIndices();
        for (size_t t = 0; t + 2 < idx.size(); t += 3)
        {
            const uint32_t q0 = idx[t], q1 = idx[t + 1], q2 = idx[t + 2];
            if (q0 >= seen.size() || q1 >= seen.size() || q2 >= seen.size()) continue;
            const Tri tri{ seen[q0], seen[q1], seen[q2], part };
            if (std::max({ tri.a.x, tri.b.x, tri.c.x }) < cx - w * 0.5f || std::min({ tri.a.x, tri.b.x, tri.c.x }) > cx + w * 0.5f ||
                std::max({ tri.a.y, tri.b.y, tri.c.y }) < cy - h * 0.5f || std::min({ tri.a.y, tri.b.y, tri.c.y }) > cy + h * 0.5f) continue;
            const float det = (tri.b.x - tri.a.x) * (tri.c.y - tri.a.y) - (tri.c.x - tri.a.x) * (tri.b.y - tri.a.y);
            for (int j = 0; j < ROWS; ++j)
                for (int i = 0; i < COLS; ++i)
                {
                    const float x = cx + w * (float(i) / (COLS - 1) - 0.5f), y = cy + h * (float(j) / (ROWS - 1) - 0.5f);
                    Hit& best = top[size_t(j) * COLS + i];
                    const float before = best.depth;
                    Probe(tri, x, y, best);
                    if (best.depth == before) continue;
                    const float u = ((x - tri.a.x) * (tri.c.y - tri.a.y) - (tri.c.x - tri.a.x) * (y - tri.a.y)) / det;
                    const float v = ((tri.b.x - tri.a.x) * (y - tri.a.y) - (x - tri.a.x) * (tri.b.y - tri.a.y)) / det;
                    spot[size_t(j) * COLS + i] = { part, { q0, q1, q2 }, { 1.0f - u - v, u, v } };
                }
        }
    }
    for (int j = 0; j < ROWS; ++j)
        for (int i = 0; i < COLS; ++i)
        {
            const Hit& t = top[size_t(j) * COLS + i];
            if (t.part >= 0)
                under(Vector3(cx + w * (float(i) / (COLS - 1) - 0.5f), cy + h * (float(j) / (ROWS - 1) - 0.5f), t.depth), spot[size_t(j) * COLS + i]);
        }
    for (const Under& k : m_under)
        if (!has(m_parts, k.part)) m_parts.push_back(k.part);
    m_turn = Quaternion::IDENTITY;
    m_fresh = true;
    m_width = w; m_height = h;
    m_start = -1.0f;
    m_clock = -1.0;
    // Bolts are never tightened alike: from 36 to 65 km/h into a wall.
    static std::minstd_rand luck(20261224);
    m_hold = std::uniform_real_distribution<float>(10.0f, 18.0f)(luck);
    m_loose_pos.clear(); m_loose_normal.clear();
    m_host = f.host;
    return true;
}

bool LicensePlate::Update(const Actor& a)
{
    if (m_host < 0 || m_host >= int(a.ar_flexbodies.size())) return false;
    const auto& fb = a.ar_flexbodies[m_host];
    uint64_t revision = 0;
    for (int i : m_parts)
        if (i < int(a.ar_flexbodies.size())) revision += a.ar_flexbodies[i].GetMeshRevision();
    if (m_revision == revision) return false;
    const auto& now = fb.GetPositions();
    const size_t n = m_near.size();
    Vector3 middle = Vector3::ZERO;
    for (uint32_t i : m_near)
    {
        if (i >= now.size() || !Finite(now[i])) return false;
        middle += now[i];
    }
    middle /= float(n);
    m_revision = revision;

    // The turn of the panel under it (Mueller et al. 2016, as in FlexBody.cpp), then what is left: the dents, smoothed.
    Vector3 col[3] = { Vector3::ZERO, Vector3::ZERO, Vector3::ZERO };
    for (size_t k = 0; k < n; ++k)
    {
        const Vector3 r = m_near_rest[k] - m_middle, d = now[m_near[k]] - middle;
        col[0] += d * r.x; col[1] += d * r.y; col[2] += d * r.z;
    }
    const auto solve = [&](Quaternion q) {
        for (int it = 0; it < 40; ++it)
        {
            const Vector3 r0 = q * Vector3::UNIT_X, r1 = q * Vector3::UNIT_Y, r2 = q * Vector3::UNIT_Z;
            const Vector3 om = (r0.crossProduct(col[0]) + r1.crossProduct(col[1]) + r2.crossProduct(col[2]))
                / (std::fabs(r0.dotProduct(col[0]) + r1.dotProduct(col[1]) + r2.dotProduct(col[2])) + 1e-7f);
            const float len = om.length();
            if (len < 1e-4f) break;
            q = Quaternion(Radian(std::min(len, 1.5f)), om / len) * q;
            q.normalise();
        }
        return q;
    };
    const auto match = [&](const Quaternion& q) {       // the greater, the better the turn
        return (q * Vector3::UNIT_X).dotProduct(col[0]) + (q * Vector3::UNIT_Y).dotProduct(col[1]) + (q * Vector3::UNIT_Z).dotProduct(col[2]);
    };
    m_turn = solve(m_turn);
    if (m_fresh)
    {
        // The frame of the host can be turned any way, and from the wrong side the search stops at a wrong answer.
        for (float x : { -0.5f, 0.5f })
            for (float y : { -0.5f, 0.5f })
                for (float z : { -0.5f, 0.5f })
                {
                    const Quaternion q = solve(Quaternion(0.5f, x, y, z));
                    if (match(q) > match(m_turn)) m_turn = q;
                }
        for (const Quaternion& start : { Quaternion(0, 1, 0, 0), Quaternion(0, 0, 1, 0), Quaternion(0, 0, 0, 1) })
        {
            const Quaternion q = solve(start);
            if (match(q) > match(m_turn)) m_turn = q;
        }
        m_fresh = false;
    }
    std::vector<Vector3> left(n);
    for (size_t k = 0; k < n; ++k) left[k] = now[m_near[k]] - middle - m_turn * (m_near_rest[k] - m_middle);
    m_pos.resize(m_rest.size());
    m_dent = 0.0f;
    for (size_t i = 0; i < m_rest.size(); ++i)
    {
        Vector3 d = Vector3::ZERO;
        for (size_t k = 0; k < n; ++k) d += left[k] * m_weight[i * n + k];
        const float len = d.length();
        if (len > 0.2f) d *= 0.2f / len;
        m_dent += std::min(len, 0.2f) / float(m_rest.size());
        m_pos[i] = middle + m_turn * (m_rest[i] - m_middle) + d;
    }
    // Metal that would come through pushes the sheet out where it does.
    const Vector3 out = m_turn * m_out;
    const auto grid = [](int i, int j) { return size_t(j) * (NX + 1) + i; };
    std::vector<float> push(m_pos.size(), 0.0f);
    bool pushed = false;
    for (const Under& k : m_under)
    {
        Vector3 q = Vector3::ZERO;
        const auto& metal = a.ar_flexbodies[k.part];
        const auto& at = metal.GetPositions();
        if (std::max({ k.i[0], k.i[1], k.i[2] }) >= at.size()) continue;
        for (int c = 0; c < 3; ++c) q += at[k.i[c]] * k.w[c];
        if (k.part != m_host)
        {
            const auto &from = metal.GetFrameBasis(), &to = fb.GetFrameBasis();
            q = from.GetColumn(0) * q.x + from.GetColumn(1) * q.y + from.GetColumn(2) * q.z + metal.GetFrameOrigin() - fb.GetFrameOrigin();
            q = Vector3(q.dotProduct(to.GetColumn(0)), q.dotProduct(to.GetColumn(1)), q.dotProduct(to.GetColumn(2)));
        }
        const float fx = k.u * NX, fy = k.v * NY;
        const int i = std::min(int(fx), NX - 1), j = std::min(int(fy), NY - 1);
        const float x = fx - i, y = fy - j;
        const Vector3 sheet = (m_pos[grid(i, j)] * (1 - x) + m_pos[grid(i + 1, j)] * x) * (1 - y)
            + (m_pos[grid(i, j + 1)] * (1 - x) + m_pos[grid(i + 1, j + 1)] * x) * y;
        const float need = std::min((q - sheet).dotProduct(out) + std::min(0.003f, -k.rest), 0.25f);
        if (!(need > 0.0005f) || (k.part != m_host && need > 0.06f)) continue;      // another part that far out has come off
        pushed = true;
        for (size_t p = 0; p < m_pos.size(); ++p)
        {
            const float d = (m_rest[p] - m_center).squaredDistance(k.at);
            push[p] = std::max(push[p], need * std::min(1.0f, 1.12f * std::exp(-d / 0.03f)));
        }
    }
    if (pushed)
        for (size_t p = 0; p < m_pos.size(); ++p)
        {
            m_pos[p] += out * push[p];
            m_dent += push[p] / float(m_pos.size());
        }
    m_normal.assign(m_pos.size(), Vector3::ZERO);
    for (size_t k = 0; k + 2 < m_index.size(); k += 3)
    {
        const uint32_t i0 = m_index[k], i1 = m_index[k + 1], i2 = m_index[k + 2];
        const Vector3 f = (m_pos[i1] - m_pos[i0]).crossProduct(m_pos[i2] - m_pos[i0]);
        m_normal[i0] += f; m_normal[i1] += f; m_normal[i2] += f;
    }
    for (Vector3& v : m_normal) v = v.normalisedCopy();
    return true;
}

bool LicensePlate::Strike(const Actor& a, double clock)
{
    if (m_pos.empty() || m_near.empty()) return false;
    const auto& fb = a.ar_flexbodies[m_host];
    const auto& basis = fb.GetFrameBasis();
    Vector3 speed = Vector3::ZERO;
    for (uint32_t i : m_near) speed += a.ar_nodes[fb.GetLocators()[i].ref].Velocity;
    speed = speed / float(m_near.size());
    const Vector3 place = fb.GetFrameOrigin(), local = m_turn * m_out;
    const Vector3 out = basis.GetColumn(0) * local.x + basis.GetColumn(1) * local.y + basis.GetColumn(2) * local.z;
    const float dt = float(clock - m_clock);
    if (m_start < 0.0f) m_start = m_dent;
    if (m_clock < 0.0 || dt < 0.0f || dt > 0.3f || (place - m_place).length() > 1.0f + speed.length() * dt * 2.0f + m_speed.length() * dt)
        m_speed = speed;                        // just put on, moved to another place, or not looked at for a while
    m_clock = clock;
    m_place = place;
    const float blow = (m_speed - speed).dotProduct(out);
    m_speed += (speed - m_speed) * (1.0f - std::exp(-std::max(dt, 0.0f) / 0.15f));
    return (blow > m_hold || m_dent - m_start > 0.045f) && a.GetDeformedBeamCount() > 0;
}

LoosePlate LicensePlate::Drop(const Actor& a)
{
    LoosePlate out;
    const auto& fb = a.ar_flexbodies[m_host];
    const auto& basis = fb.GetFrameBasis();
    const auto turn = [&](const Vector3& v) { return basis.GetColumn(0) * v.x + basis.GetColumn(1) * v.y + basis.GetColumn(2) * v.z; };
    std::array<Vector3, 4> c;
    const size_t corner[4] = { 0, size_t(NX), size_t(NY) * (NX + 1) + NX, size_t(NY) * (NX + 1) };
    for (int i = 0; i < 4; ++i) c[i] = turn(m_pos[corner[i]]) + fb.GetFrameOrigin();
    Vector3 o, x, y, z;
    LoosePlate::Frame(c, o, x, y, z);
    m_loose_pos.resize(m_pos.size()); m_loose_normal.resize(m_pos.size());
    for (size_t i = 0; i < m_pos.size(); ++i)
    {
        const Vector3 q = turn(m_pos[i]) + fb.GetFrameOrigin() - o, n = turn(m_normal[i]);
        const float bend = Math::Clamp(q.dotProduct(z), -0.06f, 0.06f);
        m_loose_pos[i] = Vector3(q.dotProduct(x), q.dotProduct(y), bend);
        out.low = std::max(out.low, -bend); out.high = std::max(out.high, bend);
        m_loose_normal[i] = Vector3(n.dotProduct(x), n.dotProduct(y), n.dotProduct(z));
    }
    // It goes on with the speed of the panel, a little away from it.
    Vector3 speed = Vector3::ZERO;
    for (uint32_t i : m_near) speed += a.ar_nodes[fb.GetLocators()[i].ref].Velocity;
    speed = speed / float(m_near.size()) + z * 0.9f + Vector3::UNIT_Y * 0.6f;
    out.owner = a.ar_instance_id;
    out.width = m_width; out.height = m_height;
    const Vector3 spin = x * -3.0f + z * 2.0f;
    for (int i = 0; i < 4; ++i)
    {
        const Vector3 arm = x * ((i == 1 || i == 2) ? 0.5f : -0.5f) * m_width + y * (i > 1 ? 0.5f : -0.5f) * m_height;
        out.pos[i] = o + z * 0.01f + arm;
        out.prev[i] = out.pos[i] - (speed + spin.crossProduct(arm)) / 240.0f;      // see Step()
    }
    return out;
}

void LoosePlate::Frame(const std::array<Vector3, 4>& p, Vector3& origin, Vector3& x, Vector3& y, Vector3& z)
{
    origin = (p[0] + p[1] + p[2] + p[3]) * 0.25f;
    x = (p[1] - p[0] + p[2] - p[3]).normalisedCopy();
    y = p[3] - p[0] + p[2] - p[1];
    y = (y - x * y.dotProduct(x)).normalisedCopy();
    z = x.crossProduct(y);
}

void LoosePlate::Step(const std::vector<std::unique_ptr<Actor>>& actors, const TerrainHeightQuery* ground, const Collisions* collisions, float gravity, float time)
{
    constexpr float DT = 1.0f / 240.0f, SKIN = 0.012f;
    const Vector3 middle = (pos[0] + pos[1] + pos[2] + pos[3]) * 0.25f;
    std::vector<const Actor*> around;
    bool pushed = false;
    for (const auto& a : actors)
    {
        if (!a || a->ar_num_nodes <= 0) continue;
        const Vector3 lo = a->ar_bounding_box.getMinimum() - Vector3(0.6f, 0.6f, 0.6f), hi = a->ar_bounding_box.getMaximum() + Vector3(0.6f, 0.6f, 0.6f);
        if (middle.x < lo.x || middle.y < lo.y || middle.z < lo.z || middle.x > hi.x || middle.y > hi.y || middle.z > hi.z) continue;
        around.push_back(a.get());
        pushed = pushed || std::fabs(a->GetSpeedKmh()) > 1.0f;
    }
    const float level = std::fabs((pos[1] - pos[0]).crossProduct(pos[3] - pos[0]).normalisedCopy().y);
    if (still > (level > 0.5f ? 0.7f : 5.0f) && held < 0 && !pushed) return;     // longer when it leans on something

    const VehicleHulls hulls(around);
    if (!clear)
    {
        clear = true;
        for (const Vector3& p : pos) clear = clear && !hulls.Inside(p, SKIN);
    }
    const int steps = std::clamp(int(std::lround(time / DT)), 1, 12);
    const Vector3 before = middle;
    const Vector3 corner = pos[0];
    for (int s = 0; s < steps; ++s)
    {
        Vector3 o, x, y, z;
        Frame(pos, o, x, y, z);
        for (int i = 0; i < 4; ++i)
        {
            Vector3 v = (pos[i] - prev[i]) / DT;
            // A sheet cuts the air edgeways and brakes hard flat on.
            const float flat = v.dotProduct(z);
            v -= z * (flat * std::min(1.0f, 0.35f * std::fabs(flat) * DT));
            v.y += gravity * DT;
            if (i == held)
            {
                Vector3 want = (target - pos[i]) * 14.0f;
                const float most = 9.0f + 5.0f * strength, len = want.length();
                if (len > most) want *= most / len;
                v += (want - v) * std::min(1.0f, 40.0f * strength * DT);
            }
            else if (held >= 0) v *= 1.0f - 1.5f * DT;
            const float len = v.length();
            if (len > 60.0f) v *= 60.0f / len;
            prev[i] = pos[i];
            pos[i] += v * DT;
        }
        if (still > 0.2f && still < 3.0f && level < 0.5f)       // on its edge it falls over sooner or later
            for (Vector3& p : pos)
                if (p.y > o.y) p += z * 0.0006f;
        const auto keep = [&](int a, int b, float length) {
            const Vector3 d = pos[b] - pos[a];
            const float len = d.length();
            if (len < 1e-5f) return;
            const Vector3 fix = d * (0.5f * (len - length) / len);
            pos[a] += fix; pos[b] -= fix;
        };
        const float across = std::sqrt(width * width + height * height);
        for (int k = 0; k < 8; ++k)
        {
            keep(0, 1, width); keep(3, 2, width); keep(0, 3, height); keep(1, 2, height);
            keep(0, 2, across); keep(1, 3, across);
            const Vector3 twist = (pos[0] + pos[2] - pos[1] - pos[3]) * 0.25f;     // flat
            pos[0] -= twist; pos[2] -= twist; pos[1] += twist; pos[3] += twist;
        }
        // Bent, it rests on its belly.
        const float skin = SKIN + (z.y > 0.0f ? low : high) * std::fabs(z.y);
        for (int i = 0; i < 4; ++i)
        {
            Vector3& p = pos[i];
            if (clear) hulls.PushOut(p, prev[i], SKIN, DT);
            const auto touch = [&](const Vector3& n, float depth) {
                p += n * depth;
                Vector3 v = p - n * depth - prev[i];
                const float into = v.dotProduct(n);
                Vector3 along = v - n * into;
                const float slide = along.length();
                const float grip = 0.45f * std::max(0.0f, -into) + 0.45f * std::fabs(gravity) * DT * DT;
                along *= slide > 1e-7f ? std::max(0.0f, 1.0f - (grip + slide * 0.01f) / slide) : 0.0f;
                prev[i] = p - along - n * (into < 0.0f ? -into * 0.22f : into);
            };
            if (collisions != nullptr)
            {
                Vector3 n = Vector3::ZERO; float depth = 0.0f; ground_model_t* gm = nullptr;
                if (collisions->queryPointCollision(p, skin, n, depth, gm) && depth > 0.0f) touch(n, std::min(depth, 0.5f));
            }
            if (ground != nullptr)
            {
                const float top = ground->getHeightAt(p.x, p.z) + skin;
                if (p.y < top) touch(Vector3::UNIT_Y, top - p.y);
            }
        }
    }
    const float moved = std::max(((pos[0] + pos[1] + pos[2] + pos[3]) * 0.25f - before).length(), (pos[0] - corner).length());
    still = held < 0 && moved < 0.05f * float(steps) * DT ? still + float(steps) * DT : 0.0f;
}

} // namespace RoR
