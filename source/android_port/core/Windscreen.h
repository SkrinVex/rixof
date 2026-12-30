// SPDX-License-Identifier: GPL-3.0-or-later
#pragma once
#include "BodyDirt.h"
#include "RoRActor.h"
#include <cstdint>
#include <memory>
#include <vector>

namespace RoR {

/// The windscreen of a vehicle: what lies on it (drops, mud, snow, a wet film) on a grid over the pane, and the wipers and the
/// washer that take it off. A blade cleans exactly the cells it passes, and it is drawn on the same glass, wherever the glass
/// has been bent to. From the lines ;rixof_windscreen, ;rixof_wiper and ;rixof_washer of the .truck file.
class Windscreen
{
public:
    static constexpr int W = 128, H = 64;           // cells: across, up the slope
    static constexpr int POINTS = 8;                // along a blade, for drawing
    static constexpr int MAX_WIPERS = 4, MAX_JETS = 6;

    enum Mode : uint8_t { OFF = 0, PAUSES = 1, SLOW = 2, FAST = 3 };

    /// What the replay keeps of one moment. The pane in between is worked out again from the last kept one.
    struct Moment { float phase = 0.f, spray = 0.f, rain = 0.f, snow = 0.f, speed = 0.f, flow = 0.f, side = 0.f; uint8_t mode = 0; bool under = false, idle = true; uint32_t jumps = 0; };
    struct Picture { uint32_t id = 0; std::vector<uint8_t> cells; };    // drops, mud, snow, film

    /// None when the vehicle names no windscreen or the mesh has none.
    static std::shared_ptr<Windscreen> Make(Actor& a, const WindscreenDef& def, bool isRear = false);

    struct Air { float rain = 0.f, snow = 0.f, speed = 0.f; bool under = false; };       // under water
    void Step(const Actor& a, const Air& air, bool power, float dt);
    void Swing(float dt);

    // --- the switch
    void SetMode(int m) { m_mode = static_cast<uint8_t>(m < 0 ? 0 : m > 3 ? 3 : m); }
    int  GetMode() const { return m_mode; }
    /// Fluid on the glass for that long, and a few strokes after it.
    void Wash(float seconds) { m_spray_left = std::max(m_spray_left, seconds); }
    bool Spraying() const { return m_spray > 0.02f; }
    float Spray() const { return m_spray; }                 // pressure at the nozzles, 0..1
    /// 0 = parked, 0.5 = at the far end, on to 1 = parked again
    float Phase() const { return m_phase; }
    bool Moving() const { return m_moving; }
    float Scrape() const { return m_scrape; }               // 0..1: how dry the glass under the blades is
    float Flow() const { return m_flow; }                   // m that the drops have run down; in the wind of driving they go up
    float SideWet() const { return m_side; }                // 0..1: drops on the other windows
    bool HasWipers() const { return !m_wipers.empty(); }
    bool HasWasher() const { return !m_nozzles.empty(); }

    // --- for drawing
    uint32_t Revision() const { return m_revision; }
    void Bytes(uint8_t* rgba) const;                        // W * H * 4
    /// Per wiper: pivot in the world, normal of the glass at it, POINTS places along the blade seen from the pivot, POINTS normals.
    void Poses(const Actor& a, std::vector<Ogre::Vector3>& out) const;
    /// Per nozzle: where it sits and where it hits now
    void Jets(const Actor& a, float speed, std::vector<Ogre::Vector3>& out) const;
    int  Part() const { return m_part; }                    // which flexbody
    int  WiperCount() const { return static_cast<int>(m_wipers.size()); }
    const WiperDef& Definition(int i) const { return m_wipers[static_cast<size_t>(i)].def; }
    Ogre::Vector2 Pivot(int i) const { return { m_wipers[static_cast<size_t>(i)].u, m_wipers[static_cast<size_t>(i)].v }; }     // on the pane, m
    int  NozzleCount() const { return static_cast<int>(m_nozzles.size()); }
    bool NozzleDrawn(int i) const { return m_drawn[static_cast<size_t>(i)] != 0; }
    float Coverage() const;                                 // share of the glass the blades reach
    void Mask(uint8_t* cells) const;                        // W * H: 0 = no glass, 1 = glass, 2 = and a blade passes there
    /// The pane in the coordinates of the .truck file: lower left corner as the driver sees it, then across, up the slope, outwards
    void InFile(const Actor& a, Ogre::Vector3 out[4]) const;
    /// Of the pane in the frame of BodyDirt::Pose, as it was built
    Ogre::Vector3 Center() const { return m_center; }
    Ogre::Vector3 Normal() const { return m_n; }
    float Width() const { return m_w; }
    float Height() const { return m_h; }
    float BackEnd() const { return m_back; }                // the glass that is furthest to the rear
    float Top() const { return m_top; }

    // --- replay, saves, tests
    std::shared_ptr<const Picture> Keep();                  // a picture of now; the same one as long as nothing changes
    void Restore(const Picture* p);                         // none = clean
    Moment Now() const { return { m_phase, m_spray, m_air.rain, m_air.snow, m_air.speed, m_flow, m_side, m_mode, m_air.under, !m_busy, m_jumps }; }
    /// Goes on from the present state to that moment, dt later. A picture it was kept with comes after it, see Restore().
    void Follow(const Moment& m, float dt);
    void SetPhase(float phase) { m_phase = phase; }
    void Clean();
    float Mean(int channel, bool reached) const;            // over the cells the wipers reach, or over the others
    bool Idle() const { return !m_busy; }

private:
    struct Cell { uint16_t tri; float a, b; };              // barycentric, may lie a little outside
    struct Reach { float at; uint16_t cell; float along; }; // which share of the stroke passes it, and where on the blade
    struct Mount { float u = 0.f, v = 0.f; Ogre::Vector3 off; };     // on the body: a spot on the glass and how far from there, see Own()
    struct Wiper { WiperDef def; float u = 0.f, v = 0.f; Mount mount; std::vector<Reach> reach; };
    void Fall(const Air& air, float dt);
    void Run(const Air& air, float dt);
    void Turn(float before, float dt);
    void Changed();
    void Sweep(float from, float to, float dt);
    void Squirt(float dt);
    void TakeMud(const Actor& a);
    void Glass(const Actor& a, float u, float v, Ogre::Vector3& pos, Ogre::Vector3& normal) const;
    int  Spot(float u, float v, uint32_t k[3], float& s, float& t, Ogre::Vector2& beyond) const;
    Ogre::Matrix3 Own(const std::vector<Ogre::Vector3>& p) const;
    Ogre::Vector3 Mounted(const Actor& a, const Mount& m) const;
    static float Stroke(float phase);

    int m_part = -1;                                        // flexbody
    std::vector<uint32_t> m_tris;                           // vertices of the outer pane, three each
    std::vector<Ogre::Vector2> m_flat;                      // per vertex of m_tris: metres in the plane of the pane
    std::vector<Cell> m_cells;                              // W * H, the nearest triangle where there is no glass
    std::vector<uint8_t> m_on;                              // 1 = glass
    std::vector<uint16_t> m_list;                           // cells with glass
    std::vector<uint8_t> m_reached;                         // by any blade
    Ogre::Vector3 m_center, m_n, m_u, m_v;
    Ogre::Vector3 m_own_n, m_own_u, m_own_v;                // the same three, see Own()
    uint16_t m_corner[4] = { 0, 0, 0, 0 };                  // cells at the left, right, lower and upper edge of the glass
    float m_w = 0.f, m_h = 0.f, m_back = 0.f, m_top = 0.f;
    std::vector<int8_t> m_flip;                             // per triangle: the normals of the mesh may point inwards
    std::vector<Wiper> m_wipers;
    std::vector<Mount> m_nozzles;
    std::vector<Ogre::Vector2> m_hits;
    std::vector<uint8_t> m_drawn;

    std::vector<float> m_water, m_mud, m_snow, m_film;
    std::vector<float> m_box, m_box_wet;                    // the mud and the drops of the body where the pane is: MX * MY
    static constexpr int MX = 8, MY = 4;
    uint32_t m_box_rev = 0;
    float m_since_box = 0.f, m_since_fall = 0.f;
    float m_box_side = 0.f;                                 // the drops of the body beside the other windows
    bool m_box_known = true;                                // false = what the body carries now is on the glass already
    uint32_t m_jumps = 0;                                   // changes a replay can not work out

    uint8_t m_mode = 0;
    float m_phase = 0.f, m_wait = 0.f, m_spray = 0.f, m_spray_left = 0.f, m_wash_wet = 0.f, m_scrape = 0.f, m_flow = 0.f, m_side = 0.f;
    int m_strokes = 0;                                      // still to do after the washer
    bool m_moving = false, m_busy = false;
    Air m_air;
    uint32_t m_revision = 1;
    std::shared_ptr<const Picture> m_kept;
    uint32_t m_kept_rev = 0;
};

/// Takes out of a part of the body what the lines ;rixof_cut name.
void CutPieces(const Actor& a, FlexBodyInstance& fb);

} // namespace RoR
