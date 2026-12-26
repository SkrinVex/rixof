// SPDX-License-Identifier: GPL-3.0-or-later
#include "RoRSimulationNode.h"
#include <godot_cpp/classes/rendering_server.hpp>
#include <algorithm>
#include <cmath>
#include <cstring>

using namespace godot;

namespace {
Vector3 out(const Ogre::Vector3& v) { return Vector3(v.x, v.y, v.z); }
Ogre::Vector3 in(const Vector3& v) { return Ogre::Vector3(static_cast<float>(v.x), static_cast<float>(v.y), static_cast<float>(v.z)); }
bool finite(const Vector3& v) { return std::isfinite(v.x) && std::isfinite(v.y) && std::isfinite(v.z); }

Dictionary surface(const RoR::Snowmen::Surface& s, int bone, const Ogre::Vector3& center = Ogre::Vector3::ZERO)
{
    PackedVector3Array pos, normal;
    PackedFloat32Array deep;
    PackedInt32Array index, coarse;
    for (const auto& p : s.pos) pos.push_back(out(p));
    for (const auto& n : s.normal) normal.push_back(out(n));
    for (float d : s.deep) deep.push_back(d);
    for (int i : s.index) index.push_back(i);
    for (int i : s.coarse) coarse.push_back(i);
    Dictionary d;
    d["bone"] = bone;
    d["center"] = out(center);
    d["pos"] = pos;
    d["normal"] = normal;
    d["deep"] = deep;
    d["index"] = index;
    d["coarse"] = coarse;
    return d;
}
} // namespace

/// Each kind: {balls, radius: [m], things: [{ball, at, turn: Quaternion, box: AABB, corners: [], mass, hold, melt, limp}]}, see core/Snowmen.h.
/// Snowmen that are there already are removed.
void RoRSimulationNode::set_snowman_kinds(const Array& kinds)
{
    sync_step();
    std::vector<RoR::Snowmen::Kind> list;
    for (int i = 0; i < kinds.size(); ++i)
    {
        const Dictionary d = kinds[i];
        RoR::Snowmen::Kind k;
        k.balls = std::clamp(static_cast<int>(d.get("balls", 3)), 2, RoR::Snowmen::MAX_BALLS);
        const Array radius = d.get("radius", Array());
        for (int b = 0; b < k.balls && b < radius.size(); ++b) k.radius[b] = std::clamp(static_cast<float>(static_cast<double>(radius[b])), 0.08f, 1.5f);
        const Array things = d.get("things", Array());
        for (int t = 0; t < things.size() && t < RoR::Snowmen::MAX_THINGS; ++t)
        {
            const Dictionary e = things[t];
            RoR::Snowmen::Thing thing;
            thing.ball = std::clamp(static_cast<int>(e.get("ball", 0)), 0, k.balls - 1);
            thing.at = in(e.get("at", Vector3()));
            const Quaternion q = static_cast<Quaternion>(e.get("turn", Quaternion())).normalized();
            thing.turn = Ogre::Quaternion(static_cast<float>(q.w), static_cast<float>(q.x), static_cast<float>(q.y), static_cast<float>(q.z));
            const AABB box = e.get("box", AABB());
            thing.lo = in(box.position);
            thing.hi = in(box.position + box.size);
            const PackedVector3Array corners = e.get("corners", PackedVector3Array());
            for (int c = 0; c < corners.size() && c < 32; ++c) thing.corners.push_back(in(corners[c]));
            for (int c = 0; c < 8 && corners.is_empty(); ++c)
                thing.corners.push_back(Ogre::Vector3(c & 1 ? thing.hi.x : thing.lo.x, c & 2 ? thing.hi.y : thing.lo.y, c & 4 ? thing.hi.z : thing.lo.z));
            thing.mass = std::clamp(static_cast<float>(static_cast<double>(e.get("mass", 0.1))), 0.01f, 20.f);
            thing.hold = static_cast<float>(static_cast<double>(e.get("hold", 2.0)));
            thing.melt = static_cast<float>(static_cast<double>(e.get("melt", 0.7)));
            thing.limp = std::clamp(static_cast<float>(static_cast<double>(e.get("limp", 0.0))), 0.f, 0.95f);
            k.things.push_back(thing);
        }
        list.push_back(std::move(k));
    }
    m_world.GetSnowmen().Clear();
    m_world.GetSnowmen().SetKinds(std::move(list));
}

/// What a snowman is made of, one surface per bone of pose_snowman(): three whole balls of radius 1, then their pieces.
/// The things a kind wears follow after them.
Array RoRSimulationNode::get_snowman_surfaces() const
{
    Array list;
    for (int b = 0; b < RoR::Snowmen::MAX_BALLS; ++b) list.push_back(surface(RoR::Snowmen::PatternOf(b).whole, b));
    for (int b = 0; b < RoR::Snowmen::MAX_BALLS; ++b)
    {
        const auto& cells = RoR::Snowmen::PatternOf(b).cells;
        for (size_t c = 0; c < cells.size(); ++c) list.push_back(surface(cells[c].surface, RoR::Snowmen::CellBone(RoR::Snowmen::FirstCell(b) + static_cast<int>(c)), cells[c].center));
    }
    return list;
}

int RoRSimulationNode::add_snowman(int kind, const Vector3& at, double yaw, double size, int64_t seed, int tag)
{
    sync_step();
    if (!finite(at) || !std::isfinite(yaw) || !std::isfinite(size)) return 0;
    return m_world.GetSnowmen().Add(kind, in(at), static_cast<float>(yaw), static_cast<float>(size), static_cast<uint32_t>(seed), tag);
}

bool RoRSimulationNode::remove_snowman(int id)
{
    sync_step();
    return m_world.GetSnowmen().Remove(id);
}

void RoRSimulationNode::clear_snowmen()
{
    sync_step();
    m_world.GetSnowmen().Clear();
}

/// id, revision, kind of every snowman, of the shown moment of a replay too. The same revision looks the same.
PackedInt32Array RoRSimulationNode::get_snowman_revisions() const
{
    sync_step();
    PackedInt32Array list;
    const auto put = [&](const RoR::Snowmen::Picture& p, int revision) { list.push_back(p.id); list.push_back(revision); list.push_back(p.kind); };
    if (m_replay_shown)
        for (const auto& s : m_replay_snowmen) put(*s.left, s.left == s.right ? static_cast<int>(s.left->revision) : -1);
    else
        for (const auto& s : m_world.GetSnowmen().Pictures()) put(*s, static_cast<int>(s->revision));
    return list;
}

Dictionary RoRSimulationNode::get_snowman(int id) const
{
    sync_step();
    Dictionary d;
    for (const auto& s : m_world.GetSnowmen().List())
        if (s.id == id)
        {
            d["id"] = s.id;
            d["kind"] = s.kind;
            d["tag"] = s.tag;
            d["at"] = out(s.at);
            d["yaw"] = s.yaw;
            d["size"] = s.size;
            d["melted"] = s.melted;
            d["untouched"] = s.untouched;
            d["moving"] = s.moving;
            d["snow"] = m_world.GetSnowmen().SnowLeft(id);
            d["pieces"] = m_world.GetSnowmen().BodyCount(id);
            d["height"] = m_world.GetSnowmen().HighestAt(id);
        }
    return d;
}

const RoRSimulationNode::SnowmanMoment* RoRSimulationNode::snowman_moment(int id, SnowmanMoment& live) const
{
    if (m_replay_shown)
    {
        for (const auto& s : m_replay_snowmen) if (s.left->id == id) return &s;
        return nullptr;
    }
    live.left = live.right = m_world.GetSnowmen().PictureOf(id);
    return live.left ? &live : nullptr;
}

/// Moves the bones of a RenderingServer skeleton, relative to `origin`. Returns [no ball is broken, radius of its puddle, water in
/// it, x, y, z of its foot, half the size of the box around `origin` it is in]; empty = there is none.
PackedFloat32Array RoRSimulationNode::pose_snowman(int id, const RID& skeleton, const Vector3& origin) const
{
    sync_step();
    PackedFloat32Array info;
    SnowmanMoment live;
    const SnowmanMoment* m = snowman_moment(id, live);
    if (!m) return info;
    const auto &a = *m->left, &b = *m->right;
    const float f = m->left == m->right || a.bones.size() != b.bones.size() ? 0.f : m_replay_fraction;
    RenderingServer* rs = RenderingServer::get_singleton();
    const int count = skeleton.is_valid() ? std::min<int>(rs->skeleton_get_bone_count(skeleton), static_cast<int>(a.bones.size())) : 0;
    const Ogre::Vector3 from = in(origin);
    float reach = 0.f;
    for (int i = 0; i < count; ++i)
    {
        RoR::Snowmen::Bone p = a.bones[static_cast<size_t>(i)];
        const RoR::Snowmen::Bone& q = b.bones[static_cast<size_t>(i)];
        if (f > 0.f && p.size > 0.f && q.size > 0.f)
        {
            p.pos += (q.pos - p.pos) * f;
            const float side = p.rot.w * q.rot.w + p.rot.x * q.rot.x + p.rot.y * q.rot.y + p.rot.z * q.rot.z < 0.f ? -f : f;
            p.rot = Ogre::Quaternion(p.rot.w * (1.f - f) + q.rot.w * side, p.rot.x * (1.f - f) + q.rot.x * side, p.rot.y * (1.f - f) + q.rot.y * side, p.rot.z * (1.f - f) + q.rot.z * side);
            p.rot.normalise();
            p.size += (q.size - p.size) * f;
            p.flat += (q.flat - p.flat) * f;
            p.low += (q.low - p.low) * f;
        }
        const Ogre::Vector3 at = p.pos - from;
        if (p.size > 0.f) reach = std::max(reach, at.length() + p.size);
        // Not there: a speck inside the foot. Size 0 would leave the shader nothing to make a normal of.
        const float size = p.size > 0.f ? p.size : 1e-4f;
        Transform3D bone(Basis(Quaternion(p.rot.x, p.rot.y, p.rot.z, p.rot.w)).scaled_local(Vector3(size, size, size)), out(at));
        if (p.flat < 1.f)
        {
            bone.basis.scale(Vector3(1.f, p.flat, 1.f));
            bone.origin.y += p.low * (1.f - p.flat);
        }
        rs->skeleton_bone_set_transform(skeleton, i, bone);
    }
    for (float v : { a.whole ? 1.f : 0.f, a.pool + (b.pool - a.pool) * f, a.pool_wet + (b.pool_wet - a.pool_wet) * f, a.at.x, a.at.y, a.at.z, reach }) info.push_back(v);
    return info;
}

/// Height a snowman stands on at that place, not higher than a step above `at`: the ground, a slab, or in the snow on it.
double RoRSimulationNode::get_snowman_ground(const Vector3& at) const
{
    sync_step();
    const float x = static_cast<float>(at.x), z = static_cast<float>(at.z);
    float y = m_world.GetSurfaceHeightAt(x, z, static_cast<float>(at.y) + 1.2f);
    float ground, fresh, top, bed;
    if (const auto* c = m_world.GetCollisions(); c && c->snowAt(x, z, ground, fresh, top, bed)) y = std::max(y, bed + (top - bed) * 0.6f);
    return y;
}

/// What broke since the last call: [{type: 0 crumbs, 1 chips, 2 thud, 3 thing, at, velocity, size, actor}]
Array RoRSimulationNode::take_snow_bursts()
{
    sync_step();
    Array list;
    for (const auto& b : m_world.GetSnowmen().TakeBursts())
    {
        Dictionary d;
        d["type"] = static_cast<int>(b.type);
        d["at"] = out(b.at);
        d["velocity"] = out(b.velocity);
        d["size"] = b.size;
        d["actor"] = b.actor;
        list.push_back(d);
    }
    return list;
}

void RoRSimulationNode::knock_snowman(int id, const Vector3& at, const Vector3& impulse)
{
    sync_step();
    if (finite(at) && finite(impulse)) m_world.GetSnowmen().Knock(id, in(at), in(impulse));
}

bool RoRSimulationNode::is_snowman_near(const Vector3& at, double room) const
{
    sync_step();
    return m_world.GetSnowmen().Occupied(in(at), static_cast<float>(room));
}

void RoRSimulationNode::set_warmth(double warmth)
{
    sync_step();
    m_world.SetWarmth(std::isfinite(warmth) ? std::clamp(static_cast<float>(warmth), 0.f, 100.f) : 1.f);
}

PackedByteArray RoRSimulationNode::save_snowmen() const
{
    sync_step();
    const auto data = m_world.GetSnowmen().Save();
    PackedByteArray result;
    if (result.resize(static_cast<int64_t>(data.size())) == OK && !data.empty()) std::memcpy(result.ptrw(), data.data(), data.size());
    return result;
}

bool RoRSimulationNode::restore_snowmen(const PackedByteArray& data)
{
    sync_step();
    if (data.size() < 8 || data.size() > 4 * 1024 * 1024) return false;
    m_replay.Clear();
    return m_world.GetSnowmen().Restore(std::vector<uint8_t>(data.ptr(), data.ptr() + data.size()));
}

/// N with which snow holds a vehicle back now, for tests.
double RoRSimulationNode::get_snow_push(int actor_idx) const
{
    sync_step();
    Ogre::Vector3 sum = Ogre::Vector3::ZERO;
    for (const auto& p : m_world.GetSnowmen().Pushes()) if (p.actor == actor_idx) sum += p.force;
    return sum.length();
}
