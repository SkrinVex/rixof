// SPDX-License-Identifier: GPL-3.0-or-later
#include "RoRWorld.h"
#include "BodyDirt.h"
#include "Windscreen.h"
#include <cmath>
#include <utility>
#include <cstring>

namespace RoR {
// Little-endian desktop/Android format. v2 adds per-vehicle handling, v5 the mud and snow on it. Only values, never struct padding,
// pointers, solver caches or input events. Read and write share one layout.
struct WorldSnapshotStream {
    const std::vector<uint8_t>* input = nullptr;
    std::vector<uint8_t> output;
    size_t cursor = 0;
    bool ok = true;

    template<class T> void scalar(T& value) {
        static_assert(sizeof(T) == 4);
        if (!ok) return;
        if (input) {
            if (input->size() - cursor < 4) { ok = false; return; }
            std::memcpy(&value, input->data() + cursor, 4);
            cursor += 4;
        } else {
            auto pos = output.size();
            output.resize(pos + 4);
            std::memcpy(output.data() + pos, &value, 4);
        }
    }
    void field(int& v) { scalar(v); }
    void field(float& v) { scalar(v); if (!std::isfinite(v)) ok = false; }
    void field(bool& v) {
        int b = v;
        scalar(b);
        if (b != 0 && b != 1) ok = false;
        if (input) v = b != 0;
    }
    void field(int16_t& v) {
        int n = v;
        scalar(n);
        if (n < INT16_MIN || n > INT16_MAX) ok = false;
        if (input) v = static_cast<int16_t>(n);
    }
    void field(Ogre::Vector3& v) { field(v.x); field(v.y); field(v.z); }
    template<class... T> void fields(T&... v) { (field(v), ...); }
    void field(std::vector<uint8_t>& bytes, int limit) {
        int n = static_cast<int>(bytes.size());
        field(n);
        if (n < 0 || n > limit) ok = false;
        if (!ok) return;
        if (input) {
            if (input->size() - cursor < static_cast<size_t>(n)) { ok = false; return; }
            bytes.assign(input->begin() + cursor, input->begin() + cursor + n);
            cursor += n;
        } else output.insert(output.end(), bytes.begin(), bytes.end());
    }
    void expect(int n) { int value = n; field(value); if (n != value) ok = false; }

    void lite(Actor& a) {
        auto& body = a.m_lite;
        bool active = body.active;
        field(active);
        if (!ok || !active) return;
        // Reconstruct the wheel layout before decoding. CaptureLitePhysics alone
        // would discard angular velocity and start with unloaded springs.
        if (input) a.SetPhysicsStep(1.0f / 120.0f, true, true);
        expect(int(body.wheels.size()));
        if (!body.active || !ok) { ok = false; return; }
        fields(body.pos, body.vel, body.rot.w, body.rot.x, body.rot.y, body.rot.z, body.angVel,
               body.dmgFront, body.dmgRear, body.dmgLeft, body.dmgRight, body.dmgRoof, body.dmgEngine);
        for (auto& w : body.wheels)
            fields(w.compression, w.prevCompression, w.spinAngle, w.omega, w.steerAngle, w.avgSlip);
    }
};

namespace {
using Stream = WorldSnapshotStream;

bool vehicle(Stream& s, int version, Actor& a, Ogre::Vector3& spawn, Ogre::Quaternion& q)
{
    s.expect(a.ar_num_nodes);
    s.expect(a.ar_num_beams);
    s.expect(a.ar_num_wheels);
    s.expect(a.ar_num_rotators);
    s.expect(a.HasEngine());
    if (!s.ok) return false;

    s.fields(spawn, q.w, q.x, q.y, q.z, a.ar_origin);
    float power = a.GetTunePowerMul(), grip = a.GetTuneGripMul();
    float susp = a.GetTuneSuspMul(), height = a.GetTuneRideHeight(), psi = a.GetTyrePressure();
    int tyres = a.GetTyreKind();
    s.fields(power, grip, susp, height, psi, tyres);
    if (version >= 2) {
        auto h = a.GetHandling();
        s.fields(h.frontGrip, h.rearGrip, h.steeringLock, h.steeringReturn, h.brakeFront, h.finalDrive);
        if (s.input && s.ok) a.SetHandling(h);
    }
    Actor::SuspensionTuning setup = a.GetSuspension();
    if (version >= 4)
        for (int i = 0; i < 2; ++i)
            s.fields(setup.spring[i], setup.bump[i], setup.rebound[i], setup.height[i], setup.antiroll[i]);
    if (!s.ok) return false;
    if (s.input) {
        a.SetTuning(power, grip, susp, height);
        if (version >= 4) a.SetSuspension(setup);
        a.SettleSuspension();
        a.SetTyreKind(tyres);
        a.SetTyrePressure(psi);
        a.m_spawn_position = spawn;
        a.m_spawn_rotation = q;
    }
    s.fields(a.ar_parking_brake, a.ar_headlight_mode, a.ar_headlights_on, a.ar_beacons_on,
             a.ar_fog_lights_on, a.ar_blinker_mode, a.ar_hydro_dir_state, a.ar_wheel_speed,
             a.ar_fuel_level, a.ar_oil_level, a.ar_coolant_level, a.ar_engine_temp_c,
             a.ar_engine_damage, a.ar_radiator_damage, a.ar_fuel_tank_damage,
             a.ar_engine_seized, a.ar_thermal_wear, a.ar_engine_flooded, a.ar_intake_water,
             a.ar_hydrolocked, a.ar_fire_intensity, a.ar_fire_risk, a.ar_fuel_tank_heat,
             a.ar_fire_timer, a.ar_fire_burn_rem, a.ar_exploded);
    if (version >= 8) {
        auto& fired = a.ar_airbags;
        s.fields(fired.mask, fired.age);
        if (!s.ok || fired.mask < 0 || fired.mask > 3 || fired.age < 0.f || fired.age > 1.2f) return false;
        if (s.input) fired.mask &= (1 << a.ar_occupants.airbags.modules.size()) - 1;
    } else if (s.input) a.ar_airbags = {};
    if (s.input) a.ar_airbag_sensor = {};
    int zone = a.ar_fire_zone;
    s.field(zone);
    if (!s.ok || zone < 0 || zone > 3) return false;
    if (s.input) a.ar_fire_zone = static_cast<uint8_t>(zone);
    if (a.ar_engine) {
        auto& engine = *a.ar_engine;
        bool running = engine.isRunning(), contact = engine.hasContact();
        int gear = engine.getGear();
        float rpm = engine.getRPM();
        s.fields(running, contact, gear, rpm);
        if (!s.ok || gear < -1 || gear > engine.getNumGears()) return false;
        if (s.input) {
            a.SetEngineRunning(running);
            engine.pushNetworkState(rpm, 0, gear, running, contact);
        }
    }
    for (int i = 0; i < a.ar_num_nodes; ++i) {
        auto& n = a.ar_nodes[i];
        bool damaged = n.nd_damaged;
        s.fields(n.RelPosition, n.Velocity, damaged, n.nd_scrape, n.nd_scrape_dir_x, n.nd_scrape_dir_y);
        if (!s.ok || n.RelPosition.squaredLength() > 1e12f || n.Velocity.squaredLength() > 1e10f) return false;
        if (s.input) {
            n.nd_damaged = damaged;
            n.AbsPosition = a.ar_origin + n.RelPosition;
            n.Forces = Ogre::Vector3::ZERO;
        }
    }
    for (int i = 0; i < a.ar_num_beams; ++i) {
        auto& b = a.ar_beams[i];
        s.fields(b.L, b.refL, b.strength, b.maxposstress, b.maxnegstress,
                 b.minmaxposnegstress, b.bm_broken, b.bm_disabled);
        if (!s.ok || b.L < 0 || b.refL < 0) return false;
    }
    for (int i = 0; i < a.ar_num_rotators; ++i) s.field(a.ar_rotators[i].angle);
    for (int i = 0; i < a.ar_num_wheels; ++i) {
        auto& w = a.ar_wheels[i];
        s.fields(w.wh_speed, w.wh_avg_speed, w.wh_is_detached);
        size_t k = i;
        if (k >= a.ar_wheel_pressure.size() || k >= a.ar_wheel_deflation.size() ||
            k >= a.ar_wheel_punctured.size() || k >= a.ar_wheel_shredded.size()) return false;
        bool flat = a.ar_wheel_punctured[i], shredded = a.ar_wheel_shredded[i];
        s.fields(a.ar_wheel_pressure[i], a.ar_wheel_deflation[i], flat, shredded);
        if (s.input) {
            a.ar_wheel_punctured[i] = flat;
            a.ar_wheel_shredded[i] = shredded;
        }
    }
    if (s.input && s.ok) {
        a.CalculateAveragePosition();
        a.UpdateBoundingBoxes();
        a.m_restored_pose = true;
    }
    s.lite(a);
    if (version >= 5) {
        BodyDirt::Picture dirt;
        if (!s.input && a.ar_dirt && a.ar_dirt->Shown()) dirt = *a.ar_dirt->Shown();
        s.fields(dirt.nx, dirt.ny, dirt.nz);
        s.field(dirt.cells, 1 << 20);
        s.field(dirt.wheels, 1 << 10);
        if (version >= 7) s.field(dirt.wet, 1 << 20);
        if (s.input && s.ok) {
            a.CleanDirt();
            if (!dirt.cells.empty()) a.ar_dirt = BodyDirt::From(a, dirt);       // nothing if the box has another size by now
            if (a.ar_dirt) a.ar_dirt->ShadeLamps(a, a.ar_dirt->Shown().get());
        }
    }
    if (version >= 6) {
        Windscreen* w = a.ar_windscreen.get();
        int mode = w ? w->GetMode() : 0;
        float phase = w ? w->Phase() : 0.f;
        Windscreen::Picture glass;
        if (!s.input && w && !w->Idle()) glass = *w->Keep();
        s.fields(mode, phase);
        s.field(glass.cells, 1 << 20);
        if (s.input && s.ok)        // the glass is found when the meshes are loaded
            a.ar_windscreen_kept = { std::clamp(mode, 0, 3), std::isfinite(phase) ? std::clamp(phase, 0.f, 1.f) : 0.f, std::move(glass.cells) };
    }
    if (version >= 9) {
        s.fields(a.ar_brake_circuit_damage[0], a.ar_brake_circuit_damage[1],
                 a.ar_brake_circuit_fluid[0], a.ar_brake_circuit_fluid[1],
                 a.ar_brake_circuit_pressure[0], a.ar_brake_circuit_pressure[1],
                 a.ar_handbrake_cable_snapped,
                 a.ar_battery_charge, a.ar_battery_health, a.ar_battery_dead);
        for (int i = 0; i < a.ar_num_wheels; ++i) {
            auto& w = a.ar_wheels[i];
            s.fields(w.wh_disc_warp, w.wh_disc_cracked);
        }
        if (s.input && s.ok) {
            a.ar_brake_line_damage = std::max(a.ar_brake_circuit_damage[0], a.ar_brake_circuit_damage[1]);
            a.ar_brake_fluid_level = 0.5f * (a.ar_brake_circuit_fluid[0] + a.ar_brake_circuit_fluid[1]);
            a.ar_brake_line_pressure = 0.5f * (a.ar_brake_circuit_pressure[0] + a.ar_brake_circuit_pressure[1]);
            if (a.ar_engine) a.ar_engine->setBatteryCrankFactor(a.GetBatteryCrankFactor());
        }
    } else if (s.input) {
        a.ResetBrakeHydraulics();
        a.ResetBattery();
        for (int i = 0; i < a.ar_num_wheels; ++i) {
            a.ar_wheels[i].wh_disc_warp = 0.0f;
            a.ar_wheels[i].wh_disc_cracked = false;
        }
    }
    if (version >= 10) {
        s.field(a.ar_disassembled);
        if (s.input && s.ok) {
            for (int i = 0; i < a.ar_num_beams; ++i)
                a.ar_beams[i].bm_disassembled = a.ar_disassembled && a.ar_beams[i].bm_broken;
            a.m_prev_broken_for_fire = a.GetBrokenBeamCount();
            a.m_prev_deformed_for_fire = a.GetDeformedBeamCount();
        }
    } else if (s.input) {
        a.ar_disassembled = false;
        for (int i = 0; i < a.ar_num_beams; ++i)
            a.ar_beams[i].bm_disassembled = false;
    }
    return s.ok;
}

using Actors = std::vector<std::unique_ptr<Actor>>;
template<class T, class Encode>
bool links(Stream& s, std::vector<T>& list, int count, Encode encode)
{
    if (!s.input) {
        list.erase(std::remove_if(list.begin(), list.end(), [count](const T& t) {
            return t.actorA >= count || t.actorB >= count;
        }), list.end());
    }
    int size = static_cast<int>(list.size());
    s.field(size);
    if (!s.ok || size < 0 || size > 65536) return false;
    if (s.input) list.resize(size);
    for (auto& t : list) {
        s.fields(t.actorA, t.actorB);
        if (!s.ok || t.actorA < 0 || t.actorA >= count || t.actorB < -1 || t.actorB >= count ||
            !encode(t) || !s.ok) return false;
    }
    return true;
}

bool connections(Stream& s, const Actors& actors, int count, std::vector<RoRWorld::CouplerLock>& locks,
                 std::vector<RoRWorld::ActiveHookLock>& hooks, std::vector<RoRWorld::WorldTether>& ropes)
{
    auto node = [&](int a, int n) { return a >= 0 && n >= 0 && n < actors[a]->ar_num_nodes; };
    auto coupler = [&](int a, int n) { return a >= 0 && n >= 0 && n < int(actors[a]->ar_couplers.size()); };
    return links(s, locks, count, [&](auto& t) {
        s.fields(t.couplerA, t.couplerB, t.locked, t.armed, t.restDist);
        return coupler(t.actorA, t.couplerA) && (t.locked ? coupler(t.actorB, t.couplerB) : t.actorB == -1);
    }) && links(s, hooks, count, [&](auto& t) {
        s.fields(t.hookIdx, t.hookNode, t.targetNode, t.state, t.currentLength, t.timer);
        return t.hookIdx >= 0 && t.hookIdx < int(actors[t.actorA]->ar_hooks.size()) &&
               node(t.actorA, t.hookNode) && node(t.actorB, t.targetNode) && (t.state == 1 || t.state == 2);
    }) && links(s, ropes, count, [&](auto& t) {
        s.fields(t.id, t.nodeA, t.nodeB, t.worldAnchorB, t.restLength, t.minLength, t.maxLength,
                 t.spring, t.damp, t.breakForce, t.autoShrinkRate, t.tieMaxStress,
                 t.kind, t.group, t.tying, t.invisible);
        return t.id > 0 && t.id < INT32_MAX && t.kind >= 0 && t.kind <= 3 &&
               node(t.actorA, t.nodeA) && (t.actorB == -1 || node(t.actorB, t.nodeB)) && t.restLength >= 0;
    });
}

bool dummies(Stream& s, int version, std::vector<CrashDummy>& passengers, int count)
{
    int size = int(passengers.size());
    s.field(size);
    if (!s.ok || size < 0 || size > int(CrashDummy::MAX_COUNT)) return false;
    if (s.input) passengers.resize(size);
    for (auto& d : passengers) {
        s.fields(d.id, d.actorIdx, d.seatSlot, d.baseSeatLocal, d.manualOffset, d.hasSteeringWheel,
                 d.steerLocal, d.cabMinLocal, d.cabMaxLocal, d.hasCabinBounds, d.stayInCabin,
                 d.ragdollInCabin, d.ejected, d.ejectGraceTimer, d.ejectExitTimer, d.peakImpactG,
                 d.headPos, d.headFwd, d.headUp);
        if (version >= 3)
            s.fields(d.bodyScale, d.reclineDeg, d.yawDeg, d.anchorHip, d.isDriver, d.customSeat, d.hasFeet,
                     d.feetLocal[0], d.feetLocal[1]);
        else if (s.input) {
            d.isDriver = d.seatSlot == 0;
            d.customSeat = d.seatSlot >= 4;
        }
        if (!s.ok || d.actorIdx < 0 || d.actorIdx >= count || d.id < 1 || d.id >= INT32_MAX) return false;
        int n = int(d.seatLabel.size());
        s.field(n);
        if (!s.ok || n < 0 || n > 256) return false;
        if (s.input) d.seatLabel.resize(n);
        for (char& ch : d.seatLabel) {
            int value = static_cast<unsigned char>(ch);
            s.field(value);
            if (s.input) ch = static_cast<char>(value);
        }
        for (int j = 0; j < CrashDummy::NUM_NODES; ++j)
            s.fields(d.pos[j], d.prevPos[j], d.invMass[j]);
    }
    return s.ok;
}
} // namespace

std::vector<uint8_t> RoRWorld::SaveSnapshot(int count)
{
    if (count < 1 || count > GetActorCount() || m_active_actor_idx < 0 || m_active_actor_idx >= count) return {};
    Stream s;
    constexpr int version = 10;
    s.expect(version);
    s.fields(count, m_active_actor_idx, m_physics_detail);
    for (int i = 0; i < count; ++i) {
        auto& a = *m_actors[i];
        if (a.m_traffic || a.IsNetworked() || !vehicle(s, version, a, m_actor_spawn_positions[i], m_actor_spawn_rotations[i]))
            return {};
    }
    auto locks = m_coupler_locks;
    std::vector<ActiveHookLock> hooks;
    for (auto& h : m_hook_locks) if (h.state) hooks.push_back(h);
    std::vector<WorldTether> ropes;
    for (auto& t : m_tethers) if (t.active && !t.broken) ropes.push_back(t);
    if (!connections(s, m_actors, count, locks, hooks, ropes)) return {};
    std::vector<CrashDummy> passengers;
    for (auto& d : m_dummies) if (d.actorIdx >= 0 && d.actorIdx < count) passengers.push_back(d);
    if (!dummies(s, version, passengers, count)) return {};
    return std::move(s.output);
}

bool RoRWorld::RestoreSnapshot(const std::vector<uint8_t>& bytes, const std::vector<SnapshotVehicle>& specs)
{
    if (specs.empty() || specs.size() > MAX_WORLD_ACTORS) return false;
    Stream s;
    s.input = &bytes;
    int count = int(specs.size()), active = 0, detail = 0;
    int version = 0;
    s.field(version);
    if (version < 1 || version > 10) return false;
    s.expect(count);
    s.fields(active, detail);
    if (!s.ok || active < 0 || active >= count || detail < 0 || detail > 1) return false;

    // Stage the complete replacement. A missing mod or stale attachment must
    // never leave the player with half of their previous scene removed.
    Actors actors;
    std::vector<Ogre::Vector3> positions(count);
    std::vector<Ogre::Quaternion> rotations(count);
    for (int i = 0; i < count; ++i) {
        const auto& spec = specs[i];
        auto pending = std::exchange(m_pending_section_config, spec.section);
        Ogre::Vector3 unused;
        auto a = CreateGroundedActor(spec.text, spec.filename, 0, 0, 0, unused);
        m_pending_section_config = std::move(pending);
        if (!a || a->ar_section_config != spec.section || !vehicle(s, version, *a, positions[i], rotations[i])) return false;
        actors.push_back(std::move(a));
    }
    std::vector<CouplerLock> locks;
    std::vector<ActiveHookLock> hooks;
    std::vector<WorldTether> ropes;
    std::vector<CrashDummy> passengers;
    if (!connections(s, actors, count, locks, hooks, ropes) ||
        !dummies(s, version, passengers, count) || s.cursor != bytes.size()) return false;
    m_actors.swap(actors);
    m_actor_spawn_positions.swap(positions);
    m_actor_spawn_rotations.swap(rotations);
    m_coupler_locks.swap(locks);
    m_hook_locks.swap(hooks);
    m_tethers.swap(ropes);
    m_next_tether_id = 1;
    for (auto& t : m_tethers) m_next_tether_id = std::max(m_next_tether_id, t.id + 1);
    m_active_actor_idx = active;
    m_pending_section_config.clear();
    m_dummies.swap(passengers);
    m_next_dummy_id = 1;
    for (auto& d : m_dummies) m_next_dummy_id = std::max(m_next_dummy_id, d.id + 1);
    m_dummy_accumulator = 0;
    m_loose_plates.clear();
    ClearNodeGrab();
    m_traffic_wake_events.clear();
    m_pending_net_impacts.clear();
    m_accumulator = 0;
    SetPhysicsDetail(detail);
    SetPaused(m_world_paused);
    return true;
}
} // namespace RoR
