// SPDX-License-Identifier: GPL-3.0-or-later
// How a ball of snow looks and where it breaks. Made once, the same for everybody: the numbers of a snowman decide the rest.
#include "Snowmen.h"
#include <algorithm>
#include <array>
#include <cmath>
#include <map>

namespace RoR {
using Ogre::Vector3;

namespace {

float Hash(int x, int y, int z)
{
    uint32_t h = uint32_t(x) * 374761393u + uint32_t(y) * 668265263u + uint32_t(z) * 2147483647u;
    h = (h ^ (h >> 13)) * 1274126177u;
    return float((h ^ (h >> 16)) & 0xffffu) / 65535.f;
}

/// -1..1, smooth
float Value(const Vector3& p)
{
    const float fx = std::floor(p.x), fy = std::floor(p.y), fz = std::floor(p.z);
    const int x = int(fx), y = int(fy), z = int(fz);
    const auto ease = [](float t) { return t * t * (3.f - 2.f * t); };
    const float u = ease(p.x - fx), v = ease(p.y - fy), w = ease(p.z - fz);
    const auto mix = [](float a, float b, float t) { return a + (b - a) * t; };
    const auto row = [&](int j, int k) { return mix(Hash(x, y + j, z + k), Hash(x + 1, y + j, z + k), u); };
    return 2.f * mix(mix(row(0, 0), row(1, 0), v), mix(row(0, 1), row(1, 1), v), w) - 1.f;
}

struct Sphere { std::vector<Vector3> dir; std::vector<int> index; };

/// Icosahedron with every side cut into n parts. Triangles turn clockwise seen from outside, as Godot wants them.
Sphere Geodesic(int n)
{
    const float g = (1.f + std::sqrt(5.f)) * 0.5f;
    const Vector3 v[12] = { {-1, g, 0}, {1, g, 0}, {-1, -g, 0}, {1, -g, 0}, {0, -1, g}, {0, 1, g}, {0, -1, -g}, {0, 1, -g}, {g, 0, -1}, {g, 0, 1}, {-g, 0, -1}, {-g, 0, 1} };
    const int f[20][3] = { {0,11,5}, {0,5,1}, {0,1,7}, {0,7,10}, {0,10,11}, {1,5,9}, {5,11,4}, {11,10,2}, {10,7,6}, {7,1,8}, {3,9,4}, {3,4,2}, {3,2,6}, {3,6,8}, {3,8,9}, {4,9,5}, {2,4,11}, {6,2,10}, {8,6,7}, {9,8,1} };
    Sphere s;
    std::map<std::array<int, 3>, int> seen;
    const auto put = [&](const Vector3& p) {
        const Vector3 d = p.normalisedCopy();
        const std::array<int, 3> key{ int(std::lround(d.x * 5000.f)), int(std::lround(d.y * 5000.f)), int(std::lround(d.z * 5000.f)) };
        const auto it = seen.find(key);
        if (it != seen.end()) return it->second;
        s.dir.push_back(d);
        return seen[key] = int(s.dir.size()) - 1;
    };
    for (const auto& t : f)
    {
        const auto at = [&](int i, int j) { return put(v[t[0]] + (v[t[1]] - v[t[0]]) * (float(i) / n) + (v[t[2]] - v[t[0]]) * (float(j) / n)); };
        for (int i = 0; i < n; ++i)
            for (int j = 0; j < n - i; ++j)
            {
                const int a = at(i, j), b = at(i + 1, j), c = at(i, j + 1);
                s.index.insert(s.index.end(), { a, c, b });
                if (i + j < n - 1) { const int d = at(i + 1, j + 1); s.index.insert(s.index.end(), { b, c, d }); }
            }
    }
    return s;
}

void Normals(Snowmen::Surface& m)
{
    m.normal.assign(m.pos.size(), Vector3::ZERO);
    for (size_t i = 0; i + 2 < m.index.size(); i += 3)
    {
        const Vector3 &a = m.pos[m.index[i]], &b = m.pos[m.index[i + 1]], &c = m.pos[m.index[i + 2]];
        const Vector3 n = (c - a).crossProduct(b - a);
        for (int k = 0; k < 3; ++k) m.normal[m.index[i + k]] += n;
    }
    for (auto& n : m.normal) n.normalise();
}

Snowmen::Pattern Cut(std::vector<Vector3> site, int salt)
{
    Snowmen::Pattern out;
    const int n = int(site.size());
    for (int i = 0; i < n; ++i)
        site[i] += Vector3(Hash(i, salt, 1) - 0.5f, Hash(i, salt, 2) - 0.5f, Hash(i, salt, 3) - 0.5f) * 0.26f;

    const Sphere fine = Geodesic(6), rough = Geodesic(3);
    for (const auto& d : fine.dir) out.whole.pos.push_back(d * Snowmen::Shape(d));
    out.whole.index = fine.index;
    std::vector<int> same;                      // every corner of the rough ball is one of the fine one
    for (const auto& d : rough.dir)
        same.push_back(int(std::max_element(fine.dir.begin(), fine.dir.end(), [&](const Vector3& a, const Vector3& b) { return a.dotProduct(d) < b.dotProduct(d); }) - fine.dir.begin()));
    for (int i : rough.index) out.whole.coarse.push_back(same[size_t(i)]);
    out.whole.deep.assign(fine.dir.size(), 0.f);
    Normals(out.whole);

    float total = 0.f;
    for (int i = 0; i < n; ++i)
    {
        Snowmen::Cell c;
        Snowmen::Surface& m = c.surface;
        for (const Vector3& d : rough.dir)
        {
            // Halfway to every neighbour, or the outside of the ball. The nearest one counts; a mean of high power rounds the edges.
            float sum = 0.f, nearest = 1e9f;
            int who = -1;
            for (int j = 0; j < n; ++j)
            {
                if (j == i) continue;
                const Vector3 to = site[j] - site[i];
                const float along = d.dotProduct(to);
                if (along < 1e-4f) continue;
                const float t = 0.5f * to.squaredLength() / along;
                if (t > 4.f) continue;
                sum += std::pow(t, -16.f);
                if (t < nearest) { nearest = t; who = j; }
            }
            float wall = 1.f;
            for (int k = 0; k < 4; ++k)
            {
                const float r = Snowmen::Shape((site[i] + d * wall).normalisedCopy());
                const float b = site[i].dotProduct(d);
                wall = -b + std::sqrt(std::max(b * b - site[i].squaredLength() + r * r, 1e-6f));
            }
            if (who >= 0 && nearest < wall && std::find(c.next.begin(), c.next.end(), who) == c.next.end()) c.next.push_back(who);
            float t = std::pow(sum + std::pow(wall, -16.f), -1.f / 16.f);
            const Vector3 p = site[i] + d * t;
            const float out_there = p.length() / Snowmen::Shape(p.normalisedCopy());
            const float deep = Ogre::Math::Clamp((0.965f - out_there) / 0.09f, 0.f, 1.f);
            t *= 1.f + deep * 0.085f * Value(p * 7.f + Vector3(float(salt), 0.f, 3.f)) + deep * 0.05f * Value(p * 15.f);
            m.pos.push_back(d * t);
            m.deep.push_back(deep);
        }
        m.index = rough.index;
        Vector3 mid = Vector3::ZERO;
        for (size_t k = 0; k + 2 < m.index.size(); k += 3)
        {
            const Vector3 &a = m.pos[m.index[k]], &b = m.pos[m.index[k + 1]], &e = m.pos[m.index[k + 2]];
            const float v = std::abs(a.dotProduct(b.crossProduct(e))) / 6.f;
            c.volume += v;
            mid += (a + b + e) * (0.25f * v);
        }
        mid = mid / c.volume;
        c.center = site[i] + mid;
        for (auto& p : m.pos) p -= mid;
        Normals(m);
        total += c.volume;
        for (int x = -1; x <= 1; ++x) for (int y = -1; y <= 1; ++y) for (int z = -1; z <= 1; ++z)
        {
            if (std::abs(x) + std::abs(y) + std::abs(z) == 0 || std::abs(x) + std::abs(y) + std::abs(z) == 2) continue;
            const Vector3 d{ float(x), float(y), float(z) };
            const auto far = std::max_element(m.pos.begin(), m.pos.end(), [&](const Vector3& a, const Vector3& b) { return a.dotProduct(d) < b.dotProduct(d); });
            if (std::none_of(c.corners.begin(), c.corners.end(), [&](const Vector3& q) { return q.squaredDistance(*far) < 0.004f; }))
                c.corners.push_back(*far);
        }
        out.cells.push_back(std::move(c));
    }
    for (int i = 0; i < n; ++i)
    {
        Snowmen::Cell& c = out.cells[i];
        c.radius = std::cbrt(c.volume * 3.f / (4.f * Ogre::Math::PI));
        c.volume /= total;
        for (int j : c.next)        // both know of each other
            if (auto& other = out.cells[j].next; std::find(other.begin(), other.end(), i) == other.end()) other.push_back(i);
    }
    return out;
}

std::array<Snowmen::Pattern, Snowmen::MAX_BALLS> CutAll()
{
    const auto ico = Geodesic(1).dir;
    std::vector<Vector3> big{ Vector3::ZERO }, middle, small;
    for (const auto& d : ico) { big.push_back(d * 0.68f); middle.push_back(d * 0.60f); }
    for (int i = 0; i < 8; ++i) small.push_back(Vector3(i & 1 ? 1.f : -1.f, i & 2 ? 1.f : -1.f, i & 4 ? 1.f : -1.f) * 0.33f);
    return { Cut(std::move(big), 11), Cut(std::move(middle), 23), Cut(std::move(small), 37) };
}

} // namespace

float Snowmen::Shape(const Vector3& d)
{
    return 1.f + 0.034f * Value(d * 1.9f + Vector3(5.f, 1.f, 9.f)) + 0.022f * Value(d * 4.3f) + 0.008f * Value(d * 9.7f);
}

const Snowmen::Pattern& Snowmen::PatternOf(int ball)
{
    static const auto all = CutAll();
    return all[static_cast<size_t>(std::clamp(ball, 0, MAX_BALLS - 1))];
}

int Snowmen::FirstCell(int ball)
{
    int n = 0;
    for (int b = 0; b < ball; ++b) n += int(PatternOf(b).cells.size());
    return n;
}

int Snowmen::CellCount() { static const int n = FirstCell(MAX_BALLS); return n; }

} // namespace RoR
