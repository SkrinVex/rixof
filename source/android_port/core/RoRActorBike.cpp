/*
    This source file is part of Rixof, based on Rigs of Rods.

    Rigs of Rods is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License version 3, as
    published by the Free Software Foundation.
*/

// Actor: two-wheelers (`;rixof_bike [max lean, degrees] [two nodes of the steering axis]`).
//
// The rider steers with the lean. The steering input asks for a lean angle; the front wheel gets the angle at which
// the turn holds the bike up at this lean and speed. What is left is done by the weight of the rider: a couple
// around the length of the bike with a limited strength. So nothing holds the bike when the tyres let go: it falls.

#include "RoRActor.h"
#include "RoRActorInternal.h"

#include <algorithm>
#include <cmath>

using namespace Ogre;
using namespace RoR;

namespace
{
constexpr float DEG = 0.01745329f;
constexpr float RIDER = 52.0f;          // the most a moving rider can do, rad/s^2
constexpr float FEET = 34.0f;           // on two feet at walking pace
constexpr float FALLEN = 68.0f * DEG;   // past this lean nobody holds a bike
}

void Actor::SetupBike(float maxLeanDeg, int headLow, int headHigh)
{
    m_bike = {};
    if (ar_num_wheels < 2 || !ar_wheels[0].wh_axis_node_0 || !ar_wheels[1].wh_axis_node_0) return;
    m_bike.maxLean = Math::Clamp(maxLeanDeg, 15.0f, 60.0f) * DEG;
    const Vector3 fwd = GetDirection();
    auto hub = [&](int i) { return ar_wheels[i].wh_axis_node_0->AbsPosition.midPoint(ar_wheels[i].wh_axis_node_1->AbsPosition); };
    m_bike.front = hub(0).dotProduct(fwd) > hub(1).dotProduct(fwd) ? 0 : 1;
    m_bike.rear = 1 - m_bike.front;
    const Vector3 axle = hub(m_bike.front) - hub(m_bike.rear);
    m_bike.wheelbase = axle.length();
    if (m_bike.wheelbase < 0.3f) return;
    const Vector3 f = axle / m_bike.wheelbase;
    const auto& rear = ar_wheels[m_bike.rear];
    const Vector3 right = f.crossProduct(Vector3::UNIT_Y);
    m_bike.axleSign = (rear.wh_axis_node_1->AbsPosition - rear.wh_axis_node_0->AbsPosition).dotProduct(right) >= 0.0f ? 1.0f : -1.0f;

    float mass = 0.0f, low = 1e9f;
    Vector3 cm = Vector3::ZERO;
    for (int i = 0; i < ar_num_nodes; ++i)
    {
        mass += ar_nodes[i].mass;
        cm += ar_nodes[i].AbsPosition * ar_nodes[i].mass;
    }
    cm /= std::max(mass, 1.0f);
    float inertia = 0.0f;
    for (int i = 0; i < ar_num_nodes; ++i)
        inertia += ar_nodes[i].mass * f.crossProduct(ar_nodes[i].AbsPosition - cm).squaredLength();
    for (int w : {m_bike.front, m_bike.rear})
        low = std::min(low, hub(w).y - ar_wheels[w].wh_radius);
    m_bike.topple = (cm.y - low) / std::max(inertia / std::max(mass, 1.0f), 0.02f);
    m_bike.hold = m_bike.maxLean;
    m_bike.steerMax = 0.60f;
    m_bike.baseSteerMax = 0.60f;
    m_bike.on = true;

    if (headLow < 0 || headHigh < 0 || headLow == headHigh || headLow >= ar_num_nodes || headHigh >= ar_num_nodes) return;
    // Two bodies hang on the steering axis: what beams join to the rear wheel is the frame, what is left and joined to the front
    // wheel turns with the bars.
    std::vector<uint8_t> hydro(ar_num_beams, 0);
    for (const auto& h : ar_hydros) if (h.hb_beam_index < hydro.size()) hydro[h.hb_beam_index] = 1;
    std::vector<uint8_t> side(ar_num_nodes, 0);
    side[headLow] = side[headHigh] = 3;
    auto fill = [&](int wheel, uint8_t mark, bool shocks)
    {
        std::vector<int> open;
        for (const node_t* n : {ar_wheels[wheel].wh_axis_node_0, ar_wheels[wheel].wh_axis_node_1})
            if (!side[n - ar_nodes]) { side[n - ar_nodes] = mark; open.push_back(static_cast<int>(n - ar_nodes)); }
        while (!open.empty())
        {
            const int at = open.back();
            open.pop_back();
            for (int i = 0; i < ar_num_beams; ++i)
            {
                const beam_t& b = ar_beams[i];
                if (hydro[i] || !b.p1 || !b.p2 || (!shocks && b.bounded != SpecialBeam::NOSHOCK)) continue;
                const int p = static_cast<int>(b.p1 - ar_nodes), q = static_cast<int>(b.p2 - ar_nodes);
                const int next = p == at ? q : q == at ? p : -1;
                if (next >= 0 && !side[next]) { side[next] = mark; open.push_back(next); }
            }
        }
    };
    fill(m_bike.rear, 1, false);
    fill(m_bike.front, 2, true);
    for (int i = 0; i < ar_num_nodes; ++i) if (side[i] == 2) m_bike.bars.push_back(i);
    m_bike.head[0] = headLow;
    m_bike.head[1] = headHigh;
}

Actor::BarsShown::BarsShown(Actor* a)
{
    if (!a || !a->m_bike.on || a->m_bike.bars.empty() || a->m_bike.shown || a->ar_exploded) return;
    const auto& wf = a->ar_wheels[a->m_bike.front];
    const auto& wr = a->ar_wheels[a->m_bike.rear];
    if (wf.wh_is_detached || wr.wh_is_detached) return;
    const Vector3 f = (wf.wh_axis_node_0->AbsPosition - wr.wh_axis_node_0->AbsPosition).normalisedCopy();
    const Vector3 side = (wr.wh_axis_node_1->AbsPosition - wr.wh_axis_node_0->AbsPosition).normalisedCopy() * a->m_bike.axleSign;
    const Vector3 up = side.crossProduct(f);
    const float lean = std::atan2(-side.y, up.y);
    // Lying on its side the bars are as they fell.
    const float angle = Math::Clamp(lean * 0.32f, -0.26f, 0.26f) * Math::Clamp((FALLEN - std::fabs(lean)) / (12.0f * DEG), 0.0f, 1.0f);
    if (std::fabs(angle) < 0.002f) return;
    const Vector3 at = a->ar_nodes[a->m_bike.head[0]].AbsPosition;
    Vector3 axis = (a->ar_nodes[a->m_bike.head[1]].AbsPosition - at).normalisedCopy();
    if (axis.dotProduct(up) < 0.0f) axis = -axis;
    const Quaternion turn(Radian(-angle), axis);
    m_actor = a;
    a->m_bike.shown = true;
    m_was.reserve(a->m_bike.bars.size());
    for (int i : a->m_bike.bars)
    {
        node_t& n = a->ar_nodes[i];
        m_was.push_back(n.AbsPosition);
        n.AbsPosition = at + turn * (n.AbsPosition - at);
    }
}

Actor::BarsShown::~BarsShown()
{
    if (!m_actor) return;
    for (size_t i = 0; i < m_was.size(); ++i) m_actor->ar_nodes[m_actor->m_bike.bars[i]].AbsPosition = m_was[i];
    m_actor->m_bike.shown = false;
}

void Actor::BikeRider(float lean, float leanRate, float speed, float yawRate, float slide, bool grounded, float& leanAccel)
{
    BikeState& b = m_bike;
    const float dt = m_step_dt;
    const float g = 9.81f;
    const float v = std::fabs(speed);
    // Handlebars need no slowing down at speed like a steering wheel: it is the lean that takes its time.
    const float inputStep = 5.0f * dt;
    b.input += Math::Clamp(ar_hydro_dir_command - b.input, -inputStep, inputStep);
    const float input = b.input;

    if (!b.fallen && !b.lifting && std::fabs(lean) > FALLEN) { b.fallen = true; b.wait = 0.0f; }
    if (b.fallen)
    {
        // The rider picks the bike up as soon as somebody wants to ride on and it has stopped sliding.
        const bool wanted = m_user_throttle > 0.1f || std::fabs(input) > 0.3f;
        b.wait = (v < 1.5f && wanted) ? b.wait + dt : 0.0f;
        b.steer = input;
        b.target = lean;
        leanAccel = 0.0f;
        if (b.wait < 0.4f) return;
        b.fallen = false;
        b.lifting = true;
    }

    float want, over = 0.0f;
    if (b.lifting)
    {
        want = 0.0f;
        if (std::fabs(lean) < 6.0f * DEG) b.lifting = false;
    }
    else
    {
        // Slow: the lean belongs to the turn the front wheel makes. Fast: the front wheel belongs to the lean.
        const float turn = std::atan(v * v * std::tan(b.steerMax) / (b.wheelbase * g));
        // The rider feels the rear tyre begin to slide and leans no deeper than this ground can carry.
        over = v > 5.0f ? std::fabs(slide) / std::max(7.0f * DEG, 1.4f / v) : 0.0f;
        if (over > 1.0f) b.hold = std::max(33.0f * DEG, b.hold - std::min(over, 2.5f) * 20.0f * DEG * dt);
        else b.hold = std::min(b.maxLean, b.hold + 18.0f * DEG * dt);
        const float cruiseCap = std::min(b.maxLean, 46.0f * DEG);
        b.hold = std::min(b.hold, cruiseCap * (1.0f - 0.10f * Math::Clamp((v - 20.0f) / 16.0f, 0.0f, 1.0f)));
        want = input * std::min(b.hold, turn);
    }
    // Smooth, confident lean rate across the whole speed range (crisp lane changes even at 120+ km/h).
    const float rate = (b.lifting ? 75.0f : 165.0f - 55.0f * Math::Clamp((v - 10.0f) / 22.0f, 0.0f, 1.0f)) * DEG * dt;
    b.target += Math::Clamp(want - b.target, -rate, rate);

    // At speed the front wheel tracks the kinematic equilibrium angle for the bike's actual lean, so the
    // rider's roll couple initiates turns monotonically in the commanded direction with zero wrong-way
    // countersteer lock or trim windup even at 120-150 km/h.
    const float sinLean = std::sin(lean), cosLean = std::max(0.35f, std::cos(lean));
    // A wide tyre rolls onto its edge in the lean and rights the bike a little: `deeper` makes up for it.
    const float miss = b.target - lean;
    if (v < 3.0f || !grounded || b.lifting) b.deeper = 0.0f;
    else if (b.deeper * miss < 0.0f) b.deeper += (0.0f - b.deeper) * std::min(1.0f, 10.0f * dt);
    else if (over < 1.0f) b.deeper = Math::Clamp(b.deeper + 4.0f * miss * dt, -8.0f, 8.0f);
    const float fast = b.lifting ? 0.0f : Math::Clamp((v - 1.5f) / 2.5f, 0.0f, 1.0f);
    float steer = input * b.steerMax * (1.0f - fast);
    if (fast > 0.0f && speed > 0.0f)
    {
        // Equilibrium turn rate for the bike's current lean angle (never turns opposite to the commanded lean).
        const float steerLean = lean + Math::Clamp(miss, -10.0f * DEG, 10.0f * DEG) * 0.18f;
        const float turnRate = Math::Clamp((g * std::sin(steerLean)) / (v * std::max(0.35f, std::cos(steerLean))), -2.5f, 2.5f);
        const float gain = b.wheelbase / v;
        // Speed-scaled trim cap (inversely proportional to v^2, matching kinematic steer scaling) + clean decay on straight/reversal.
        const float maxTrim = std::min(0.08f, 2.2f * b.wheelbase / std::max(v * v, 16.0f));
        if (!grounded || std::fabs(input) < 0.05f || b.trim * b.target < 0.0f)
            b.trim += (0.0f - b.trim) * std::min(1.0f, 6.0f * dt);
        else if (std::fabs(miss) < 8.0f * DEG)
            b.trim = Math::Clamp(b.trim + (turnRate - yawRate) * gain * 0.08f * dt, -maxTrim, maxTrim);
        steer += (std::atan(turnRate * gain) + (turnRate - yawRate) * 0.14f * (0.3f * gain + 0.015f) + b.trim) * fast;
    }
    else
        b.trim = 0.0f;
    steer = Math::Clamp(steer / b.steerMax, -1.0f, 1.0f);
    const float steerStep = 7.0f * dt;
    b.steer += Math::Clamp(steer - b.steer, -steerStep, steerStep);

    // The rider's weight; the feet when the bike stands.
    const float feet = 1.0f - Math::Clamp((v - 1.0f) / 3.0f, 0.0f, 1.0f);
    // Keep strong, predictable roll authority up through highway speeds.
    float limit = RIDER * (1.0f - 0.15f * Math::Clamp((v - 18.0f) / 22.0f, 0.0f, 1.0f));
    limit += (FEET - limit) * feet;
    if (b.lifting) limit = 75.0f;
    // The tail may twitch, the rider does not answer to every twitch.
    b.slowYaw += (yawRate - b.slowYaw) * std::min(1.0f, dt * 15.0f);
    const float fall = grounded ? b.topple * (g * sinLean - speed * b.slowYaw * cosLean) : 0.0f;
    leanAccel = Math::Clamp(115.0f * (b.target - lean) - 30.0f * leanRate - fall + b.deeper, -limit, limit);
}

void Actor::UpdateBike()
{
    BikeState& b = m_bike;
    const auto& wf = ar_wheels[b.front];
    const auto& wr = ar_wheels[b.rear];
    auto pos = [](const auto& w) { return w.wh_axis_node_0->RelPosition.midPoint(w.wh_axis_node_1->RelPosition); };
    auto vel = [](const auto& w) { return w.wh_axis_node_0->Velocity.midPoint(w.wh_axis_node_1->Velocity); };
    if (wf.wh_is_detached || wr.wh_is_detached || ar_exploded)
    {
        b.steer = ar_hydro_dir_state;
        return;
    }
    const Vector3 f = (pos(wf) - pos(wr)).normalisedCopy();
    const Vector3 side = (wr.wh_axis_node_1->RelPosition - wr.wh_axis_node_0->RelPosition).normalisedCopy() * b.axleSign;
    const Vector3 level = f.crossProduct(Vector3::UNIT_Y);      // to the right, horizontal
    if (level.squaredLength() < 0.05f) return;                  // standing on a wheel
    const Vector3 right = level.normalisedCopy();
    const Vector3 up = side.crossProduct(f);
    const float axleLean = std::atan2(-side.y, up.y);

    Vector3 cm = Vector3::ZERO, mom = Vector3::ZERO;
    float mass = 0.0f;
    for (int i = 0; i < ar_num_nodes; ++i)
    {
        const node_t& n = ar_nodes[i];
        mass += n.mass;
        cm += n.RelPosition * n.mass;
        mom += n.Velocity * n.mass;
    }
    cm /= mass;
    mom /= mass;
    float inertia = 0.0f, spin = 0.0f;
    bool grounded = false, frontGrounded = false, rearGrounded = false;
    for (int i = 0; i < ar_num_nodes; ++i)
    {
        const node_t& n = ar_nodes[i];
        const Vector3 arm = f.crossProduct(n.RelPosition - cm);
        inertia += n.mass * arm.squaredLength();
        spin += n.mass * arm.dotProduct(n.Velocity - mom);
    }
    for (int j = 0; j < wf.wh_num_nodes && !frontGrounded; ++j)
        frontGrounded = wf.wh_nodes[j]->nd_has_ground_contact || wf.wh_nodes[j]->nd_has_mesh_contact;
    for (int j = 0; j < wr.wh_num_nodes && !rearGrounded; ++j)
        rearGrounded = wr.wh_nodes[j]->nd_has_ground_contact || wr.wh_nodes[j]->nd_has_mesh_contact;
    grounded = frontGrounded || rearGrounded;
    b.air = grounded ? 0.0f : b.air + m_step_dt;
    b.leanRate = spin / std::max(inertia, 0.01f);
    // The axle shakes in its bushes, the whole bike does not: its roll rate, held to the axle in the long run.
    b.lean += b.leanRate * m_step_dt;
    b.lean = std::fabs(axleLean - b.lean) > 0.6f ? axleLean : b.lean + (axleLean - b.lean) * std::min(1.0f, m_step_dt * 2.4f);

    // Pitch angle (+ = nose up / wheelie) and pitch angular velocity around `right`
    b.pitch = std::asin(Math::Clamp(f.y, -0.99f, 0.99f));
    float pInertia = 0.0f, pSpin = 0.0f;
    for (int i = 0; i < ar_num_nodes; ++i)
    {
        const node_t& n = ar_nodes[i];
        const Vector3 pArm = right.crossProduct(n.RelPosition - cm);
        pInertia += n.mass * pArm.squaredLength();
        pSpin += n.mass * pArm.dotProduct(n.Velocity - mom);
    }
    b.pitchRate = pSpin / std::max(pInertia, 0.02f);

    const Vector3 flat = Vector3::UNIT_Y.crossProduct(right);
    const float speed = mom.dotProduct(flat);
    const float yaw = (vel(wf) - vel(wr)).dotProduct(right) / b.wheelbase;
    b.yawRate += (yaw - b.yawRate) * std::min(1.0f, m_step_dt * 7.0f);
    const float slide = std::fabs(speed) > 3.0f ? std::atan((vel(wr).dotProduct(right) - b.leanRate * wr.wh_radius * up.y) / std::fabs(speed)) : 0.0f;

    // How far the front wheel really turns, learnt cleanly at low speed where steering angles are large.
    if (std::fabs(b.steer) > 0.18f && std::fabs(b.lean) < 0.55f && std::fabs(speed) < 12.0f)
    {
        const Vector3 axle = (wf.wh_axis_node_1->RelPosition - wf.wh_axis_node_0->RelPosition).normalisedCopy();
        const float angle = std::fabs(std::asin(Math::Clamp(axle.dotProduct(f), -1.0f, 1.0f))) / std::fabs(b.steer);
        if (angle > 0.25f && angle < 0.95f) b.steerMax += (angle - b.steerMax) * std::min(1.0f, m_step_dt * 2.0f);
    }

    float accel = 0.0f;
    // Soft-body uprightness / roll couple
    BikeRider(b.lean, b.leanRate, speed, b.yawRate, slide, b.air < 0.05f, accel);
    // Universal motorcycle stunt physics: rider weight-shift wheelie (+cmd) and stoppie (-cmd).
    // Pure internal torque couple around CoM (zero artificial lift), so real rear-tyre grip & throttle
    // still drive the bike forward while the rider holds the balance point and steers smoothly on one wheel.
    float pitchAccel = 0.0f;
    if (!b.fallen && !b.lifting && std::fabs(b.lean) < 42.0f * DEG)
    {
        const float wCmd = b.wheelieCmd;
        if (wCmd > 0.05f && rearGrounded && ar_brake < 0.25f && !HasEffectiveParkingBrake())
        {
            const float driveAvail = Math::Clamp(m_user_throttle * 1.45f + (speed > 2.0f ? Math::Clamp((speed - 2.0f) / 14.0f, 0.0f, 0.65f) : 0.0f), 0.0f, 1.0f);
            if (driveAvail > 0.10f && speed > -0.5f)
            {
                // Balance angle scales cleanly with throttle (28 deg cruise .. 39 deg full gas); tapping brake drops the nose
                const float targetPitch = (26.0f + 13.0f * Math::Clamp(m_user_throttle, 0.0f, 1.0f)) * DEG * Math::Clamp(wCmd, 0.0f, 1.0f);
                const float err = targetPitch - b.pitch;
                // Crisp clutch-kick pop-up + smooth balance-point PD hold (also resists looping past 46 deg)
                const float maxPop = (22.0f + 14.0f * Math::Clamp(m_user_throttle, 0.0f, 1.0f)) * driveAvail;
                pitchAccel = Math::Clamp(46.0f * err - 11.5f * b.pitchRate, -26.0f, maxPop);
                if (b.pitch > 44.0f * DEG)
                    pitchAccel = std::min(pitchAccel, -24.0f * (b.pitch - 42.0f * DEG) - 10.0f * b.pitchRate);
            }
        }
        else if (wCmd < -0.05f && frontGrounded && speed > 4.0f && ar_brake > 0.25f)
        {
            // Front-wheel stoppie under braking
            const float targetPitch = -22.0f * DEG * Math::Clamp(-wCmd, 0.0f, 1.0f) * Math::Clamp(ar_brake, 0.0f, 1.0f);
            pitchAccel = Math::Clamp(38.0f * (targetPitch - b.pitch) - 9.0f * b.pitchRate, -24.0f, 18.0f);
        }
        else if (!frontGrounded && rearGrounded && b.pitch > 8.0f * DEG)
        {
            // Rider leans forward to set the front wheel down cleanly while damping hard fork slams
            pitchAccel = (b.pitchRate < -2.4f)
                ? Math::Clamp(-4.5f * (b.pitchRate + 2.0f), 0.0f, 10.0f)
                : Math::Clamp(-14.0f * b.pitch - 4.0f * b.pitchRate, -14.0f, 0.0f);
        }
        // Keep steering calm & steady while balanced on the rear wheel
        if (!frontGrounded && rearGrounded && b.pitch > 14.0f * DEG)
            b.target *= 0.65f;
    }

    // Match yaw rate to actual lean (+ gentle capped lead toward target) so turn-in is crisp
    // without generating premature outward centrifugal roll torque that fights the lean.
    if (b.air < 0.05f && speed > 3.0f && !b.fallen && !b.lifting)
    {
        const float leadLean = b.lean + Math::Clamp(b.target - b.lean, -12.0f * DEG, 12.0f * DEG) * 0.28f;
        const float wanted = Math::Clamp(9.81f * std::tan(leadLean) / speed, -2.5f, 2.5f);
        const float turn = Math::Clamp(14.0f * (wanted - b.yawRate), -22.0f, 22.0f) * std::min(1.0f, (speed - 3.0f) / 3.0f);
        for (int i = 0; i < ar_num_nodes; ++i)
            ar_nodes[i].Forces -= Vector3::UNIT_Y.crossProduct(ar_nodes[i].RelPosition - cm) * (ar_nodes[i].mass * turn);
    }
    if (accel != 0.0f || pitchAccel != 0.0f)
    {
        for (int i = 0; i < ar_num_nodes; ++i)
        {
            const Vector3 rel = ar_nodes[i].RelPosition - cm;
            if (accel != 0.0f)
                ar_nodes[i].Forces += f.crossProduct(rel) * (ar_nodes[i].mass * accel);
            if (pitchAccel != 0.0f)
                ar_nodes[i].Forces += right.crossProduct(rel) * (ar_nodes[i].mass * pitchAccel);
        }
    }
}
