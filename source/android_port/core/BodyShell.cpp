// SPDX-License-Identifier: GPL-3.0-or-later
#include "BodyShell.h"
#include "RoRActor.h"
#include <algorithm>
#include <cmath>

namespace RoR {
using Ogre::Vector3;

namespace {
constexpr float FINEST = 0.05f;                 // m, edge of a cube
constexpr float MOST = 220000.f;                // cubes; a lorry gets larger ones
constexpr int SIDES = 26;

struct Way { int x, y, z; Vector3 dir; };
const std::vector<Way>& Ways()
{
    static const std::vector<Way> ways = [] {
        std::vector<Way> w;
        for (int z = -1; z <= 1; ++z)
            for (int y = -1; y <= 1; ++y)
                for (int x = -1; x <= 1; ++x)
                    if (x || y || z) w.push_back({ x, y, z, Vector3(static_cast<float>(x), static_cast<float>(y), static_cast<float>(z)).normalisedCopy() });
        return w;
    }();
    return ways;
}

/// Does the triangle touch the cube around the origin with that half edge? (separating axes)
bool Touches(const Vector3 v[3], float h)
{
    const Vector3 e[3] = { v[1] - v[0], v[2] - v[1], v[0] - v[2] };
    const Vector3 n = e[0].crossProduct(e[1]);
    if (std::fabs(n.dotProduct(v[0])) > h * (std::fabs(n.x) + std::fabs(n.y) + std::fabs(n.z))) return false;
    for (const Vector3& d : e)
        for (int k = 0; k < 3; ++k)
        {
            const Vector3 axis = k == 0 ? Vector3(0.f, -d.z, d.y) : k == 1 ? Vector3(d.z, 0.f, -d.x) : Vector3(-d.y, d.x, 0.f);
            const float p = axis.dotProduct(v[0]), q = axis.dotProduct(v[1]), r = axis.dotProduct(v[2]);
            const float reach = h * (std::fabs(axis.x) + std::fabs(axis.y) + std::fabs(axis.z));
            if (std::min({ p, q, r }) > reach || std::max({ p, q, r }) < -reach) return false;
        }
    return true;            // the caller only asks for cubes within the bounds of the triangle
}
}

int BodyShell::CellAt(const Vector3& at) const
{
    const Vector3 q = (at - m_lo) / m_cell;
    if (!(q.x >= 0.f && q.y >= 0.f && q.z >= 0.f && q.x < m_nx && q.y < m_ny && q.z < m_nz)) return -1;
    return Index(static_cast<int>(q.x), static_cast<int>(q.y), static_cast<int>(q.z));
}

bool BodyShell::Solid(const Vector3& at) const
{
    const int i = CellAt(at);
    return i >= 0 && (m_cells[static_cast<size_t>(i)] & SOLID);
}

void BodyShell::Fill(const Vector3& a, const Vector3& b, const Vector3& c)
{
    const Vector3 p[3] = { (a - m_lo) / m_cell, (b - m_lo) / m_cell, (c - m_lo) / m_cell };
    int from[3], to[3], wide = 0;
    const int most[3] = { m_nx - 1, m_ny - 1, m_nz - 1 };
    for (int k = 0; k < 3; ++k)
    {
        const float lo = std::min({ p[0][k], p[1][k], p[2][k] }), hi = std::max({ p[0][k], p[1][k], p[2][k] });
        if (!std::isfinite(lo + hi)) return;
        from[k] = std::clamp(static_cast<int>(std::floor(lo)), 0, most[k]);
        to[k] = std::clamp(static_cast<int>(std::floor(hi)), 0, most[k]);
        wide += to[k] > from[k];
    }
    for (int z = from[2]; z <= to[2]; ++z)
        for (int y = from[1]; y <= to[1]; ++y)
            for (int x = from[0]; x <= to[0]; ++x)
            {
                uint32_t& cell = m_cells[static_cast<size_t>(Index(x, y, z))];
                if (cell & SOLID) continue;
                if (wide > 1)           // along one row it passes through all of them
                {
                    const Vector3 mid(x + 0.5f, y + 0.5f, z + 0.5f);
                    const Vector3 v[3] = { p[0] - mid, p[1] - mid, p[2] - mid };
                    if (!Touches(v, 0.5f)) continue;
                }
                cell |= SOLID;
            }
}

/// A cube is free in a direction when it is air and the next one that way is free, too, or lies outside.
void BodyShell::LookAround()
{
    const auto& ways = Ways();
    for (int w = 0; w < SIDES; ++w)
    {
        const Way& d = ways[static_cast<size_t>(w)];
        const uint32_t bit = 1u << w;
        const int next = Index(d.x, d.y, d.z);
        for (int k = 0; k < m_nz; ++k)
        {
            const int z = d.z > 0 ? m_nz - 1 - k : k;
            for (int j = 0; j < m_ny; ++j)
            {
                const int y = d.y > 0 ? m_ny - 1 - j : j;
                const bool edge = z + d.z < 0 || z + d.z >= m_nz || y + d.y < 0 || y + d.y >= m_ny;
                for (int i = 0; i < m_nx; ++i)
                {
                    const int x = d.x > 0 ? m_nx - 1 - i : i, q = Index(x, y, z);
                    uint32_t& cell = m_cells[static_cast<size_t>(q)];
                    if (!(cell & SOLID) && (edge || x + d.x < 0 || x + d.x >= m_nx || (m_cells[static_cast<size_t>(q + next)] & bit)))
                        cell |= bit;
                }
            }
        }
    }
}

float BodyShell::OpenAt(int cell, const Vector3& normal) const
{
    if (cell < 0) return 1.f;
    const uint32_t free = m_cells[static_cast<size_t>(cell)];
    const auto& ways = Ways();
    float open = 0.f, all = 0.f;
    for (int w = 0; w < SIDES; ++w)
    {
        const float ahead = ways[static_cast<size_t>(w)].dir.dotProduct(normal);
        if (ahead < 0.1f) continue;
        all += ahead;
        if (free & (1u << w)) open += ahead;
    }
    return all > 0.f ? open / all : 1.f;
}

float BodyShell::Reach(const Vector3& at, const Vector3& normal) const
{
    // The surface itself fills its cube: look from the air right before it.
    const auto air = [this](int cell) { return cell < 0 || !(m_cells[static_cast<size_t>(cell)] & SOLID); };
    if (const int cell = CellAt(at + normal * m_cell); air(cell)) return OpenAt(cell, normal);
    // Something else is close, like the windscreen over the edge of the dashboard. Where one of the places around is shut in, this one is, too:
    // the others lie beyond that other thing.
    float least = 2.f;
    for (const Way& w : Ways())
        if (w.dir.dotProduct(normal) > 0.3f)
            if (const int cell = CellAt(at + w.dir * (2.f * m_cell)); air(cell)) least = std::min(least, OpenAt(cell, normal));
    return least > 1.f ? 0.f : least;
}

float BodyShell::Flight(const BodyDirt::Pose& now, const Vector3& from, const Vector3& speed, float late, float life, float drag, float fall) const
{
    const Vector3 sink(0.f, fall, 0.f), start = speed - sink;
    drag = std::max(drag, 0.01f);
    bool in_air = false;
    float t = 0.f;
    for (int k = 0; k < 400 && t < life; ++k)
    {
        const float left = std::exp(-drag * t);
        const Vector3 at = now.ToLocal(from + start * ((1.f - left) / drag) + sink * t - now.velocity * (late + t)) - m_lo;
        const Vector3 v = start * left + sink - now.velocity;
        // How far it is to the grid; inside it goes cube by cube.
        const float beside = std::max({ -at.x, -at.y, -at.z, at.x - m_size.x, at.y - m_size.y, at.z - m_size.z });
        if (beside < 0.f)
        {
            const bool solid = Solid(at + m_lo);
            if (solid && in_air) return t;
            in_air |= !solid;       // thrown from inside of a part it has to get out first
        }
        else in_air = true;
        t += std::max(0.8f * m_cell, beside) / std::max(v.length(), 0.5f);
    }
    return life;
}

float BodyShell::Floor(const Vector3& lo, const Vector3& hi) const
{
    if (m_floor_known && m_floor_lo == lo && m_floor_hi == hi) return m_floor;
    m_floor_known = true; m_floor_lo = lo; m_floor_hi = hi; m_floor = lo.y;
    std::vector<float> under;
    for (float x = lo.x + 0.5f * m_cell; x < hi.x; x += 2.f * m_cell)
        for (float z = lo.z + 0.5f * m_cell; z < hi.z; z += 2.f * m_cell)
            for (float y = m_lo.y + 0.5f * m_cell; y < hi.y; y += m_cell)
                if (Solid(Vector3(x, y, z))) { under.push_back(y - 0.5f * m_cell); break; }
    if (under.empty()) return m_floor;
    const auto mid = under.begin() + static_cast<std::ptrdiff_t>(under.size() / 2);
    std::nth_element(under.begin(), mid, under.end());
    return m_floor = *mid;
}

std::shared_ptr<const BodyShell> BodyShell::Make(Actor& a, const std::vector<int>& absent)
{
    BodyDirt::Pose rest, now;
    if (!BodyDirt::RestPose(a, rest) || !BodyDirt::PoseOf(a, now)) return nullptr;
    std::vector<std::vector<Vector3>> parts(a.ar_flexbodies.size());
    Vector3 lo(1e9f, 1e9f, 1e9f), hi(-1e9f, -1e9f, -1e9f);
    for (size_t i = 0; i < parts.size(); ++i)
    {
        const FlexBodyInstance& fb = a.ar_flexbodies[i];
        if (fb.GetWheelIndex() >= 0 || std::binary_search(absent.begin(), absent.end(), static_cast<int>(i))) continue;
        parts[i] = fb.RestPositions(a);
        for (Vector3& q : parts[i]) q = rest.ToLocal(q);
        for (uint32_t v : fb.GetIndices())
        {
            if (v >= parts[i].size()) continue;
            const Vector3& q = parts[i][v];
            lo.x = std::min(lo.x, q.x); lo.y = std::min(lo.y, q.y); lo.z = std::min(lo.z, q.z);
            hi.x = std::max(hi.x, q.x); hi.y = std::max(hi.y, q.y); hi.z = std::max(hi.z, q.z);
        }
    }
    const Vector3 size = hi - lo;
    if (!(size.x > 0.2f && size.y > 0.1f && size.z > 0.2f && size.length() < 200.f)) return nullptr;

    auto shell = std::make_shared<BodyShell>();
    BodyShell& s = *shell;
    s.m_absent = absent;
    s.m_cell = std::max(FINEST, std::cbrt(size.x * size.y * size.z / MOST));
    s.m_lo = lo - Vector3(1.5f, 1.5f, 1.5f) * s.m_cell;
    s.m_nx = static_cast<int>(std::ceil(size.x / s.m_cell)) + 3;
    s.m_ny = static_cast<int>(std::ceil(size.y / s.m_cell)) + 3;
    s.m_nz = static_cast<int>(std::ceil(size.z / s.m_cell)) + 3;
    s.m_size = Vector3(static_cast<float>(s.m_nx), static_cast<float>(s.m_ny), static_cast<float>(s.m_nz)) * s.m_cell;
    s.m_cells.assign(static_cast<size_t>(s.m_nx) * s.m_ny * s.m_nz, 0u);
    for (size_t i = 0; i < parts.size(); ++i)
    {
        const auto& p = parts[i];
        const auto& idx = a.ar_flexbodies[i].GetIndices();
        for (size_t t = 0; !p.empty() && t + 2 < idx.size(); t += 3)
            if (std::max({ idx[t], idx[t + 1], idx[t + 2] }) < p.size()) s.Fill(p[idx[t]], p[idx[t + 1]], p[idx[t + 2]]);
    }
    s.LookAround();

    for (size_t i = 0; i < parts.size(); ++i)
    {
        const auto& p = parts[i];
        if (p.empty()) continue;
        FlexBodyInstance& fb = a.ar_flexbodies[i];
        const auto& normals = fb.GetNormals();
        const auto& turn = fb.GetFrameBasis();
        std::vector<uint8_t> shelter(p.size() * 2, 0);
        for (size_t v = 0; v < p.size() && v < normals.size(); ++v)
        {
            const Vector3 w = turn * normals[v];
            const Vector3 n = Vector3(w.dotProduct(now.along), w.dotProduct(now.up), w.dotProduct(now.side)).normalisedCopy();
            shelter[2 * v] = static_cast<uint8_t>(255.f * (1.f - s.Reach(p[v], n)) + 0.5f);
            shelter[2 * v + 1] = static_cast<uint8_t>(255.f * (1.f - s.Reach(p[v], -n)) + 0.5f);
        }
        fb.SetShelter(std::move(shelter));
    }
    return shell;
}

} // namespace RoR
