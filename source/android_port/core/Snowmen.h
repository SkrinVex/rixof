// SPDX-License-Identifier: GPL-3.0-or-later
#pragma once
#include "OgreMathCompat.h"
#include <cstdint>
#include <memory>
#include <vector>

namespace RoR {

class Actor;
class Collisions;
class TerrainHeightQuery;

/// Snowmen: balls of snow stacked on each other, with a hat, a carrot and so on stuck to them. Every ball is cut into cells
/// beforehand; cells and things are held together by bonds, and whatever is still bonded moves as one rigid body. A blow
/// breaks the bonds around it, presses the snow to crumbs and pushes the vehicle back a little.
/// A snowman nobody touches costs nothing but a look at the bounding boxes of the vehicles.
class Snowmen
{
public:
    static constexpr int MAX_BALLS = 3;
    static constexpr int MAX_THINGS = 40;       // per kind
    static constexpr int MAX_COUNT = 96;

    /// A surface for the renderer. `deep`: 0 = outside of the ball, 1 = where it was broken open.
    struct Surface {
        std::vector<Ogre::Vector3> pos, normal;
        std::vector<float> deep;
        std::vector<int> index, coarse;         // coarse: fewer triangles for far away, whole balls only
    };
    /// One piece of a ball of radius 1.
    struct Cell {
        Ogre::Vector3 center;                   // of mass
        float volume = 0.f, radius = 0.f;       // share of the ball; of a sphere of that volume
        std::vector<Ogre::Vector3> corners;     // from the centre
        std::vector<int> next;                  // its neighbours
        Surface surface;                        // from the centre
    };
    /// The balls of every snowman are cut the same way: big ones into more pieces than small ones.
    struct Pattern { std::vector<Cell> cells; Surface whole; };
    static const Pattern& PatternOf(int ball);          // 0 = the lowest one of three, 2 = the head
    static int FirstCell(int ball);
    static int CellCount();
    static float Shape(const Ogre::Vector3& dir);       // radius of a ball that way

    /// Something stuck to a ball. Metres, for a snowman of size 1.
    struct Thing {
        int ball = 0;
        Ogre::Vector3 at;                       // its origin, from the centre of the ball (x to the snowman's left, y up, z where it looks)
        Ogre::Quaternion turn = Ogre::Quaternion::IDENTITY;
        Ogre::Vector3 lo, hi;                   // its box, in its own frame
        std::vector<Ogre::Vector3> corners;     // its outermost points: what it lies on
        float mass = 0.1f;
        float hold = 2.f;                       // m/s: the jerk that throws it off
        float melt = 0.7f;                      // falls when only that share of the ball's radius is left
        float limp = 0.f;                       // cloth: how much of its height it loses when it lies on the ground
    };
    struct Kind {
        int balls = 3;                          // 2 or 3; the last one is the head
        float radius[MAX_BALLS] = { 0.45f, 0.32f, 0.22f };
        std::vector<Thing> things;
        int Pattern(int ball) const { return ball == balls - 1 ? 2 : ball; }
    };
    void SetKinds(std::vector<Kind> kinds) { m_kinds = std::move(kinds); }
    const std::vector<Kind>& GetKinds() const { return m_kinds; }

    /// Where everything is, for the renderer and the replay: balls, then the cells of all three patterns, then things.
    struct Bone { Ogre::Vector3 pos; Ogre::Quaternion rot; float size = 0.f, flat = 1.f, low = 0.f; };    // size 0 = not there; flat: pressed to that share of its height over pos.y + low
    struct Picture {
        uint32_t revision = 0;                  // never the same twice
        int id = 0, kind = 0;
        bool whole = true;                      // no ball is broken
        Ogre::Vector3 at;
        float pool = 0.f, pool_wet = 0.f;       // radius of the puddle under it (m), and how much water is in it (0..1)
        std::vector<Bone> bones;
        size_t Bytes() const { return sizeof(Picture) + bones.capacity() * sizeof(Bone); }
    };
    static int CellBone(int cell) { return MAX_BALLS + cell; }
    static int ThingBone(int thing) { return MAX_BALLS + CellCount() + thing; }

    struct Info {
        int id = 0, kind = 0, tag = 0;
        Ogre::Vector3 at;
        float yaw = 0.f, size = 1.f, melted = 0.f;      // melted: share of the snow
        bool untouched = true;                  // stands as it was built: nothing broken, moved or melted
        bool moving = false;
        uint32_t revision = 0;
    };
    /// `tag`: what the caller wants to know it by. Returns its id, 0 = no room.
    int Add(int kind, const Ogre::Vector3& at, float yaw, float size, uint32_t seed, int tag);
    bool Remove(int id);
    void Clear();
    int Count() const { return static_cast<int>(m_all.size()); }
    std::vector<Info> List() const;
    std::shared_ptr<const Picture> PictureOf(int id) const;
    /// All of them; those that did not change share their picture with the last call.
    std::vector<std::shared_ptr<const Picture>> Pictures() const;

    struct Around {
        const TerrainHeightQuery* ground = nullptr;
        const Collisions* collisions = nullptr;
        float gravity = -9.81f;
        float melt = 0.f;                       // 1 = a summer day, 0 = frost
        bool water = false;
        float waterLine = 0.f;
    };
    void Step(const std::vector<std::unique_ptr<Actor>>& actors, const Around& around, float dt);

    /// What the snow does to the vehicles: forces for the next batch, all on nodes of `actor`.
    struct Push { int actor, node; Ogre::Vector3 force; };
    const std::vector<Push>& Pushes() const { return m_pushes; }

    /// For the crumbs in the air and the sounds.
    struct Burst {
        enum Type { CRUMBS, CHIPS, THUD, THING } type;
        Ogre::Vector3 at, velocity;
        float size;                             // m of snow, or how loud 0..1
        int actor;                              // the vehicle that did it, -1 = none
    };
    std::vector<Burst> TakeBursts() { std::vector<Burst> out; out.swap(m_bursts); return out; }

    /// Somebody on foot: does not get through; `vel` in m/s. True when something was in the way.
    bool BlockWalker(Ogre::Vector3& pos, Ogre::Vector3& vel, float dt);
    /// A ball that flies or rolls on its own: the ground, a dummy ... pushes the snow at a point.
    void Knock(int id, const Ogre::Vector3& at, const Ogre::Vector3& impulse);
    /// Highest snow near a point, for placing: true when a snowman stands closer than `room`.
    bool Occupied(const Ogre::Vector3& at, float room) const;

    std::vector<uint8_t> Save() const;
    bool Restore(const std::vector<uint8_t>& bytes);    // false = nothing changed

    // For tests
    float SnowLeft(int id) const;               // kg
    int BodyCount(int id) const;
    float HighestAt(int id) const;              // metres over its foot

private:
    struct Part {
        int8_t ball = 0;
        int16_t cell = -1, thing = -1;          // which cell of its pattern, or which thing of its kind
        int16_t body = -1;                      // -1 = gone
        Ogre::Vector3 local;                    // its centre, from the centre of mass of the body
        Ogre::Quaternion turn;                  // in the body
        float left = 1.f;                       // of its size, the rest has melted
        float worn = 0.f;                       // 1 = pressed to crumbs; of a thing: 1 = lies limp
        float mass = 0.f, radius = 0.f;
        float sunk = 1.f;                       // m it may stay in the ground: the lowest ball was built into the snow
        float load = 0.f;                       // N s that went through it in the last moment
        Ogre::Vector3 pos;                      // world, worked out from the body
        Ogre::Vector3 blow;                     // N s it got in this step
    };
    struct Bond { int16_t a, b; float strength; bool neck; };       // N; 0 = broken
    struct Body {
        Ogre::Vector3 pos, vel, ang;
        Ogre::Quaternion rot = Ogre::Quaternion::IDENTITY;
        Ogre::Matrix3 inv_local, inv;           // of the inertia
        float mass = 0.f, inv_mass = 0.f, reach = 0.f;
        Ogre::Vector3 jerk, twist;              // change of speed in the last moment
        Ogre::Vector3 vel_was, ang_was;
        float still = 0.f;                      // s it has not left this place
        Ogre::Vector3 lies;
        Ogre::Quaternion lies_rot = Ogre::Quaternion::IDENTITY;
        int parts = 0;
        bool on_ground = false;
    };
    struct Snowman {
        int id = 0, kind = 0, tag = 0;
        Ogre::Vector3 at;
        float yaw = 0.f, size = 1.f;
        uint32_t seed = 0;
        bool standing = true;                   // its first body stays put: as it was built, or melting where it stands
        bool awake = false;
        float ball_left[MAX_BALLS] = { 1.f, 1.f, 1.f };
        Ogre::Quaternion ball_turn[MAX_BALLS];
        float lean = 0.f, lean_way = 0.f;       // radians: how the melting one bends
        float start_mass = 0.f;
        float pool = 0.f, pool_wet = 0.f;
        float settle = 0.f;                     // m melted since it last lay down
        float melt_wait = 0.f, thud_wait = 0.f;
        float neck[MAX_BALLS - 1] = { 0.f, 0.f };       // N s, as the load of a part
        float bare = 0.f;                       // s since the last snow of it melted
        std::vector<Part> parts;
        std::vector<Bond> bonds;
        std::vector<Body> bodies;
        Ogre::Vector3 lo, hi;                   // world box
        uint32_t revision = 0;
        mutable std::shared_ptr<const Picture> picture;
    };
    struct Contact;
    struct Skin;                                // the vehicles nearby

    const Cell& CellOf(const Snowman& s, const Part& p) const;
    void Build(Snowman& s) const;
    void Stack(Snowman& s) const;               // puts the parts where they belong while it stands
    void Weigh(Snowman& s, int body) const;
    void Place(Snowman& s) const;               // parts from bodies, and the world box
    void Split(Snowman& s);
    void Crumble(Snowman& s, int part, const Ogre::Vector3& vel, int actor);
    void Free(Snowman& s, int part);            // breaks its bonds
    void Melt(Snowman& s, float amount, float dt);
    void Simulate(std::vector<Snowman*>& awake, const Skin& skin, const Around& around, float dt, float ahead);
    bool Meet(Snowman& s, const Skin& skin, float dt, float ahead, bool act);     // the vehicles; act = false: only asks whether they touch
    void Tear(Snowman& s, float dt, float gravity);      // bonds that do not hold any longer
    void Changed(Snowman& s) { s.revision = ++m_revision; }
    std::shared_ptr<const Picture> Draw(const Snowman& s) const;

    std::vector<Kind> m_kinds;
    std::vector<Snowman> m_all;
    std::vector<Push> m_pushes;
    std::vector<Burst> m_bursts;
    struct Blow { int id, part; Ogre::Vector3 impulse; };
    std::vector<Blow> m_blows;                  // of walkers, for the next step
    int m_next = 1;
    uint32_t m_revision = 0;
};

} // namespace RoR
