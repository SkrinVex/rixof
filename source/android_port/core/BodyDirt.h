// SPDX-License-Identifier: GPL-3.0-or-later
#pragma once
#include "RoRActor.h"
#include <cstdint>
#include <memory>
#include <vector>

namespace RoR {

class Collisions;

/// Mud and snow stuck to a vehicle, and the water it was splashed with: amounts per cell of a coarse box that moves with its body.
/// The renderer samples the box in 3D, so every mesh gets dirty in the right place, whatever its level of detail and however bent it is.
class BodyDirt
{
public:
    /// Where the box is: x along the vehicle, y up, z to its side. Taken from averages over the body, so one torn off node
    /// does not move it.
    struct Pose {
        Ogre::Vector3 center, along, up, side, velocity;
        Ogre::Vector3 ToLocal(const Ogre::Vector3& p) const { const auto d = p - center; return { d.dotProduct(along), d.dotProduct(up), d.dotProduct(side) }; }
        Ogre::Vector3 ToWorld(const Ogre::Vector3& q) const { return center + along * q.x + up * q.y + side * q.z; }
    };
    /// What the renderer and the replay need. Never changed once it is out.
    struct Picture {
        uint32_t id = 0;                // never the same twice
        int nx = 0, ny = 0, nz = 0;
        std::vector<uint8_t> cells;     // mud, snow; x runs fastest, then y, then z
        std::vector<uint8_t> wet;       // drops, one per cell; empty = dry
        std::vector<uint8_t> wheels;    // mud, snow per wheel
    };

    explicit BodyDirt(const Actor& a);
    static bool PoseOf(const Actor& a, Pose& out);
    static bool RestPose(const Actor& a, Pose& out);        // of ar_initial_node_positions
    /// The picture of a vehicle that has none of its own yet, for the replay and for saves.
    static std::shared_ptr<BodyDirt> From(const Actor& a, const Picture& p);
    /// World position -> 0..1 in the box.
    const Ogre::Vector3& Lo() const { return m_lo; }
    Ogre::Vector3 Size() const { return Ogre::Vector3(m_nx * m_cell, m_ny * m_cell, m_nz * m_cell); }

    struct Surroundings {
        const Collisions* ground = nullptr;
        bool water = false, winter = false;
        float waterLine = 0.f;
        float rain = 0.f, snowfall = 0.f;   // 0..1, what of it reaches this vehicle
        float wetRoad = 0.f;                // 0..1
        float wash = 0.f;                   // 0..1, the lance of a car wash
    };
    void Step(const Actor& a, const Surroundings& around, float dt);
    /// Between the steps: water that stands on the ground (a puddle, a hollow in the mud, a ford) and the wheels that go through it.
    void Wade(const Actor& a, const Surroundings& around, float dt);
    static bool Splashes(const Actor& a, const Surroundings& around);     // does any wheel throw water up now?
    const std::shared_ptr<const Picture>& Shown() const { return m_shown; }
    uint32_t Revision() const { return m_shown ? m_shown->id : 0; }      // 0 = clean
    bool Clean() const { return !m_shown; }
    bool Pending() const { return m_any; }          // something is on it, whether shown yet or not
    void Restore(const Picture& p);
    /// How much light the lamps of the vehicle still give behind that dirt. None = clean.
    void ShadeLamps(Actor& a, const Picture* p) const;
    float MudAt(const Ogre::Vector3& local) const { return Sample(m_mud, local); }
    float SnowAt(const Ogre::Vector3& local) const { return Sample(m_snow, local); }
    float WetAt(const Ogre::Vector3& local) const { return Sample(m_wet, local); }
    /// Drops at the height of the windows, for vehicles that name no windscreen
    float WetAbove() const;
    /// Mean over all cells, for tests.
    float TotalMud() const;
    float TotalSnow() const;
    float TotalWet() const;

    static constexpr float INTERVAL = 0.1f;         // s between two steps
private:
    float Sample(const std::vector<float>& field, const Ogre::Vector3& local) const;
    void Publish();
    /// How much of the rain a cell gets: all on top of the body, some on its sides, next to nothing underneath.
    std::vector<uint8_t> m_open;
    int m_nx = 0, m_ny = 0, m_nz = 0;
    float m_cell = 0.2f;
    Ogre::Vector3 m_lo;
    std::vector<float> m_mud, m_snow, m_wet;
    struct Splash { float water = 0.f, silt = 0.f; };
    /// How much water a wheel throws up now, 0..1, and how much of that is mud.
    static Splash SplashOf(const Actor& a, int wheel, const Surroundings& around);
    std::vector<Splash> m_splash;                   // per wheel, since the last step: times seconds
    std::vector<float> m_wheels;                    // mud, snow per wheel
    std::shared_ptr<const Picture> m_shown;         // none = clean
    float m_since_shown = 0.f;
    bool m_any = false;
};

} // namespace RoR
