/*
    Rixof: number plates. A thin sheet fitted to the front or the rear of any vehicle, which then goes along with the
    panel under it: with a boot lid that opens, a bumper that hangs, metal that crumples.
*/
#pragma once

#include "FlexBody.h"

#include <array>
#include <memory>

namespace RoR {

struct PlateRequest
{
    bool rear = true;
    float width = 0.52f, height = 0.112f;
    float side = 0.0f, up = 0.0f;       // moved by the player, metres
    float tilt = 0.0f;                  // degrees, positive looks up
    bool fixed = false;                 // `at` (coordinates of the nodes section) says where the middle is
    Ogre::Vector3 at = Ogre::Vector3::ZERO;
    std::vector<int> skip;              // flexbodies it cannot stand on: glass, parts that are not fitted
    std::vector<int> old;               // flexbodies that are the plates the author made: ours takes their place
};

class Collisions;
class TerrainHeightQuery;

/// A plate that was knocked off: a stiff sheet carried by its four corners.
struct LoosePlate
{
    ActorInstanceID_t owner = 0;
    int end = 0;                                // 0 front, 1 rear
    std::array<Ogre::Vector3, 4> pos, prev;     // anticlockwise from the lower left one, as seen from the front
    float width = 0.52f, height = 0.112f;
    float still = 0.0f;                         // seconds it has not moved
    bool clear = false;                         // has left the car it came from, and can lie on it now
    float low = 0.0f, high = 0.0f;              // how far the bent sheet reaches behind and in front of its corners
    int held = -1;                              // the corner the player pulls
    Ogre::Vector3 target = Ogre::Vector3::ZERO;
    float strength = 1.0f;

    static void Frame(const std::array<Ogre::Vector3, 4>& p, Ogre::Vector3& origin, Ogre::Vector3& x, Ogre::Vector3& y, Ogre::Vector3& z);
    void Step(const std::vector<std::unique_ptr<Actor>>& actors, const TerrainHeightQuery* ground, const Collisions* collisions, float gravity, float dt);
};

class LicensePlate
{
public:
    /// Finds a flat place at that end of the undamaged body. False: there is none.
    bool Place(const Actor& actor, const PlateRequest& req);
    /// Follows the panel. True when the shape changed.
    bool Update(const Actor& actor);

    /// How far the metal under it was pushed in or out, metres, on the average.
    float GetDent() const { return m_dent; }
    /// Watches how hard the panel is hit from outside. True when the bolts give way. `clock`: simulated seconds.
    bool Strike(const Actor& actor, double clock);
    /// Lets go of the panel. The shape it has now is kept, see GetLoosePositions().
    LoosePlate Drop(const Actor& actor);
    const std::vector<Ogre::Vector3>& GetLoosePositions() const { return m_loose_pos; }      // in the frame of the loose plate
    const std::vector<Ogre::Vector3>& GetLooseNormals() const { return m_loose_normal; }
    /// The next Update() reports a change.
    void Refresh() { m_revision = ~0ull; }


    int GetHost() const { return m_host; }
    const Ogre::Vector3& GetRestCenter() const { return m_center; }
    float GetGap() const { return m_gap; }
    const std::vector<Ogre::Vector3>& GetPositions() const { return m_pos; }     // in the frame of the host
    const std::vector<Ogre::Vector3>& GetNormals() const { return m_normal; }
    const std::vector<Ogre::Vector2>& GetUVs() const { return m_uv; }
    const std::vector<uint32_t>& GetIndices() const { return m_index; }

private:
    struct Under                        // a spot of the metal under the sheet: in a triangle of a flexbody, and where on the sheet
    {
        int part = 0;
        uint32_t i[3] = { 0, 0, 0 };
        float w[3] = { 0, 0, 0 };
        float u = 0, v = 0, rest = 0;   // rest: height over the sheet when undamaged, below zero
        Ogre::Vector3 at = Ogre::Vector3::ZERO;
    };
    int m_host = -1;
    bool m_fresh = true;
    uint64_t m_revision = ~0ull;
    double m_clock = -1.0;
    float m_hold = 14.0f, m_start = -1.0f;              // the blow it stands, m/s; the dent it was screwed on over
    Ogre::Vector3 m_speed = Ogre::Vector3::ZERO, m_place = Ogre::Vector3::ZERO;
    float m_gap = 0.0f, m_dent = 0.0f, m_width = 0.0f, m_height = 0.0f;
    std::vector<Ogre::Vector3> m_loose_pos, m_loose_normal;
    Ogre::Vector3 m_center = Ogre::Vector3::ZERO, m_middle = Ogre::Vector3::ZERO;
    Ogre::Quaternion m_turn = Ogre::Quaternion::IDENTITY;
    std::vector<Under> m_under;
    std::vector<int> m_parts;           // the host and the others with metal under the sheet
    Ogre::Vector3 m_out = Ogre::Vector3::UNIT_Z;
    std::vector<uint32_t> m_near;                       // vertices of the host around the plate
    std::vector<Ogre::Vector3> m_near_rest;
    std::vector<float> m_weight;                        // [point * near]
    std::vector<Ogre::Vector3> m_rest, m_pos, m_normal;
    std::vector<Ogre::Vector2> m_uv;
    std::vector<uint32_t> m_index;
};

} // namespace RoR
