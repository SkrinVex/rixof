// SPDX-License-Identifier: GPL-3.0-or-later
#pragma once
#include "BodyDirt.h"
#include <cstdint>
#include <memory>
#include <vector>

namespace RoR {

/// The body of a vehicle as it was built, in cubes of some centimetres: all its parts and their glass, without the wheels.
/// It knows which places are open to the outside, so nothing has to guess from the name of a part whether it belongs to the cabin,
/// and where something that flies hits the vehicle. Coordinates: the frame of BodyDirt::Pose.
class BodyShell
{
public:
    /// None for a vehicle without a body. Tells every part how sheltered its vertices are (FlexBodyInstance::SetShelter).
    /// absent: flexbodies that are not fitted now, in rising order.
    static std::shared_ptr<const BodyShell> Make(Actor& a, const std::vector<int>& absent);
    const std::vector<int>& Absent() const { return m_absent; }

    /// How much of what flies about outside reaches a surface there that faces `normal`: 0 = shut in, 1 = nothing before it.
    float Reach(const Ogre::Vector3& at, const Ogre::Vector3& normal) const;
    bool Solid(const Ogre::Vector3& at) const;
    /// Something small thrown from `from` in the world, `late` s from now. Its speed goes over into `fall` m/s straight down, by `drag` per second.
    /// How long it flies until it hits the vehicle, which moves on as it does now; `life` when it does not.
    float Flight(const BodyDirt::Pose& now, const Ogre::Vector3& from, const Ogre::Vector3& speed, float late, float life, float drag, float fall) const;
    /// The underside of the body between those two corners
    float Floor(const Ogre::Vector3& lo, const Ogre::Vector3& hi) const;

private:
    int Index(int x, int y, int z) const { return (z * m_ny + y) * m_nx + x; }
    float OpenAt(int cell, const Ogre::Vector3& normal) const;
    int CellAt(const Ogre::Vector3& at) const;              // -1 = beside the grid
    void Fill(const Ogre::Vector3& a, const Ogre::Vector3& b, const Ogre::Vector3& c);
    void LookAround();

    std::vector<int> m_absent;
    int m_nx = 0, m_ny = 0, m_nz = 0;
    float m_cell = 0.05f;
    Ogre::Vector3 m_lo, m_size;
    static constexpr uint32_t SOLID = 1u << 31;
    mutable Ogre::Vector3 m_floor_lo, m_floor_hi;           // what Floor() was asked last
    mutable float m_floor = 0.f;
    mutable bool m_floor_known = false;
    std::vector<uint32_t> m_cells;                          // SOLID, or the directions in which it is free all the way out: one bit each
};

} // namespace RoR
