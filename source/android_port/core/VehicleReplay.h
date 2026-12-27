// SPDX-License-Identifier: GPL-3.0-or-later
#pragma once
#include "RoRWorld.h"
#include "BodyDirt.h"
#include "Windscreen.h"
#include <algorithm>
#include <array>
#include <cmath>
#include <cstdint>
#include <deque>
#include <memory>
#include <vector>

namespace RoR {

// One time line and one memory budget for the entire local scene. Sample only
// completed batches. The worker owns the history until the main thread syncs.
class VehicleReplay
{
public:
    // Length is up to the player. Memory grows with it at the rate of the 15 s clip (8 MB) up to a ceiling a phone
    // can spare; past that a crowded scene is sampled less often instead.
    static constexpr double MinSeconds = 15.0, MaxSeconds = 300.0;
    static constexpr size_t BaseBudget = 8 * 1024 * 1024, MaxBudget = 96 * 1024 * 1024;
    double Seconds() const { return seconds; }
    size_t Budget() const { return std::min(MaxBudget, size_t(double(BaseBudget) * seconds / MinSeconds)); }
    // 20 samples a second, with spare slots for frame jitter and a final snapshot on pause.
    size_t MaxFrames() const { return size_t(seconds * 20.) + 3; }
    void SetSeconds(double value) {
        value = std::isfinite(value) ? std::clamp(value, MinSeconds, MaxSeconds) : MinSeconds;
        if (value == seconds) return;
        seconds = value;
        while (frames.size() > 1 && (frames.size() > MaxFrames() || used > Budget() || frames.back().time - frames[1].time >= seconds)) {
            Leave(frames.front(), nullptr);
            used -= frames.front().Bytes();
            frames.pop_front();
        }
        nextTime = 0;
    }
    struct TireSound {
        float slip = 0.f;
        int grounded = 0;
        void Observe(const Actor& a) {
            for (int i = 0; i < a.ar_num_wheels; ++i) {
                const auto& w = a.ar_wheels[i];
                if (w.wh_is_detached) continue;
                bool touches = false;
                for (int j = 0; j < w.wh_num_nodes; ++j) {
                    const auto* n = w.wh_nodes[j];
                    if (!n || !(n->nd_has_ground_contact || n->nd_has_mesh_contact)) continue;
                    touches = true;
                    if (w.wh_mud > 0.03f) continue;     // nothing squeals in mud
                    slip = std::max(slip, std::min(n->nd_last_collision_slip.length(), n->nd_avg_collision_slip));
                }
                if (touches) ++grounded;
            }
        }
    };
    struct Sound {
        TireSound tires;
        float rpm, turbo, wheelSpeed, fire;
        int gear, deformed;
        bool running, contact, starter, hydraulics, seized, trafficDriving, blinker;
    };
    // What shines, and the mud and snow it carries.
    // Only vertices carrying paint damage. Consecutive samples share one
    // immutable list until an impact, repair or reset changes the paint.
    struct Mark { uint32_t panel, vertex; uint8_t strength, x, y; };
    struct Looks {
        uint64_t paintRevision = 0;
        std::shared_ptr<const std::vector<Mark>> marks;
        std::shared_ptr<const std::vector<uint8_t>> flares;     // output of every lamp, 0..255
        std::shared_ptr<const BodyDirt::Picture> dirt;          // none = clean
        float brake = 0.f, beaconTimer = 0.f;
        int headlight = 0, blinker = 0;
        bool headlights = false, fog = false, beacons = false, phase = false, trailerPower = false, trailerReverse = false, washed = false;
        // The windscreen: what moves on it, and every two seconds a picture. In between it is worked out again.
        AirbagDeployment airbags;
        Windscreen::Moment wipe;
        std::shared_ptr<const Windscreen::Picture> glass;
        float glassAge = 0.f;
    };
    struct Sample {
        double time;
        Ogre::Vector3 center;
        float unit, speed, throttle, brake, steer, slip;
        int broken;
        bool handbrake, lite, traffic;
        ActorInstanceID_t id;
        int nodes, beams, wheels;
        size_t offset;
        Sound sound;
        Looks looks;
    };
    struct Dummy {
        int id, seat;
        ActorInstanceID_t host;
        bool ejected, ragdoll;
        std::array<float, 3> loose;      // left hand, right hand, muscles: see CrashDummy::handOff and shock
        Ogre::Vector3 forward, up;
        std::array<Ogre::Vector3, CrashDummy::NUM_NODES> points;
    };
    struct Plate {
        ActorInstanceID_t owner;
        int end;
        std::array<Ogre::Vector3, 4> corners;
    };
    struct Link {
        int id, kind;
        ActorInstanceID_t owner, target;
        Ogre::Vector3 a, b;
    };
    struct Frame {
        double time = 0;
        std::vector<Sample> actors;
        std::vector<SnowField::Change> snow, mud;
        std::vector<uint16_t> data;
        std::vector<Dummy> dummies;
        std::vector<Link> links;
        std::vector<Plate> plates;
        std::vector<std::shared_ptr<const Snowmen::Picture>> snowmen;      // shared while they lie still
        const Plate* FindPlate(ActorInstanceID_t owner, int end) const {
            for (const auto& p : plates) if (p.owner == owner && p.end == end) return &p;
            return nullptr;
        }
        std::vector<RoRWorld::RopeCableVisual> cables;
        size_t shared = 0;      // of the lamps and the dirt that first appear in this frame
        size_t Bytes() const {
            return sizeof(Frame) + shared + (snow.capacity() + mud.capacity())*sizeof(SnowField::Change) + actors.capacity()*sizeof(Sample) + data.capacity()*sizeof(uint16_t)
                + dummies.capacity()*sizeof(Dummy) + plates.capacity()*sizeof(Plate) + links.capacity()*sizeof(Link)
                + cables.capacity()*sizeof(RoRWorld::RopeCableVisual) + snowmen.capacity()*sizeof(snowmen[0]);
        }
        const Sample* Find(const Actor& a) const {
            for (const auto& s : actors)
                if (s.id == a.ar_instance_id && s.nodes == a.ar_num_nodes && s.beams == a.ar_num_beams
                    && s.wheels == int(a.ar_wheel_shredded.size())) return &s;
            return nullptr;
        }
    };
    struct Cursor {
        const Frame& left;
        const Frame& right;
        float fraction;
    };
    void Clear() { const auto gen = generation + 1; const double keep = seconds; *this = VehicleReplay(); generation = gen; seconds = keep; }
    uint64_t Generation() const { return generation; }
    double Clock() const { return clock; }
    // Reconstruct only the requested render window. Never write into live physics.
    void RewindSnow(const SnowField& field, double seconds, float x, float z, int n, float* pixels) const
    {
        if (Count() < 2) return;
        const double time = frames.back().time - Duration() + std::clamp(seconds, 0., Duration());
        const int x0 = int(std::floor((x - field.originX()) / SnowField::FINE + .5f));
        const int z0 = int(std::floor((z - field.originZ()) / SnowField::FINE + .5f));
        for (auto f = frames.rbegin(); f != frames.rend() && f->time > time + 1e-7; ++f) {
            for (auto it = f->snow.rbegin(); it != f->snow.rend(); ++it) {
                const int i = it->x - x0, j = it->z - z0;
                if (i < 0 || j < 0 || i >= n || j >= n) continue;
                float* cell = pixels + 3 * (j*n + i);
                const float left = it->before / 255.f;
                cell[0] += (left - cell[1]) * field.fresh(x + i * SnowField::FINE, z + j * SnowField::FINE);
                cell[1] = left;
            }
        }
    }
    // The same for the mud, which is drawn from how much of it is left.
    void RewindMud(const SnowField& field, double seconds, float x, float z, int nx, int nz, uint8_t* left) const
    {
        if (Count() < 2) return;
        const double time = frames.back().time - Duration() + std::clamp(seconds, 0., Duration());
        const int x0 = int(std::floor((x - field.originX()) / SnowField::FINE + .5f));
        const int z0 = int(std::floor((z - field.originZ()) / SnowField::FINE + .5f));
        for (auto f = frames.rbegin(); f != frames.rend() && f->time > time + 1e-7; ++f)
            for (auto it = f->mud.rbegin(); it != f->mud.rend(); ++it) {
                const int i = it->x - x0, j = it->z - z0;
                if (i >= 0 && j >= 0 && i < nx && j < nz) left[size_t(j)*nx + i] = it->before;
            }
    }
    int Count() const { return int(frames.size()); }
    size_t Bytes() const { return used; }
    double Duration() const { return Count() < 2 ? 0. : std::min(seconds, frames.back().time - frames.front().time); }
    double Rate() const { return 1. / interval; }
    int VehicleCount() const { return frames.empty() ? 0 : int(frames.back().actors.size()); }

    // A deleted model cannot be drawn. Keep surviving vehicles and their
    // offsets intact, but discard orphaned attachments and empty pre-roll.
    void Prune(const RoRWorld& world)
    {
        if (frames.empty()) return;
        auto gone = [&](ActorInstanceID_t id) {
            if (id == ACTORINSTANCEID_INVALID) return false;
            for (int i = 0; i < world.GetActorCount(); ++i)
                if (world.GetActorAt(i)->ar_instance_id == id) return false;
            return true;
        };
        auto detached = [&](const auto& t) { return gone(t.owner) || gone(t.target); };
        auto remove = [](auto& v, auto test) { v.erase(std::remove_if(v.begin(), v.end(), test), v.end()); };
        for (auto& f : frames) {
            remove(f.actors, [&](const Sample& s) { return gone(s.id); });
            remove(f.dummies, [&](const Dummy& d) { return gone(d.host); });
            remove(f.plates, [&](const Plate& p) { return gone(p.owner); });
            remove(f.links, detached);
            remove(f.cables, detached);
        }
        while (!frames.empty() && frames.front().actors.empty()) {
            used -= frames.front().Bytes();
            frames.pop_front();
        }
        if (frames.empty()) Clear();
    }

    void Record(RoRWorld& world, double dt, bool end = false)
    {
        if (!world.GetActor()) { if (!frames.empty()) Clear(); return; }
        if (sealed && !end) {
            used -= frames.back().Bytes();
            carry = std::move(frames.back().snow);
            carryMud = std::move(frames.back().mud);
            frames.pop_back();
            sealed = false;
        }
        clock += dt;
        if (!frames.empty() && (end ? clock <= frames.back().time : clock + 1e-8 < nextTime)) return;

        // Recycle old storage, including the node data, after warm-up.
        Frame f;
        if (frames.size() >= MaxFrames() || (frames.size() > 1 && clock - frames[1].time >= seconds)) {
            Leave(frames.front(), &world);
            used -= frames.front().Bytes();
            f = std::move(frames.front());
            frames.pop_front();
        }
        f.time = clock;
        f.snow.clear();
        f.mud.clear();
        if (!carry.empty()) f.snow.swap(carry);
        if (!carryMud.empty()) f.mud.swap(carryMud);
        if (auto* c = world.GetCollisions()) { c->snowField().drainChanges(f.snow); c->mudField().drainChanges(f.mud); }
        f.actors.clear();
        f.dummies.clear();
        f.links.clear();
        f.plates.clear();
        for (const auto& p : world.GetLoosePlates()) f.plates.push_back({p.owner, p.end, p.pos});
        f.snowmen = world.GetSnowmen().Pictures();
        size_t words = 0;
        for (int i = 0; i < world.GetActorCount(); ++i) {
            const auto* a = world.GetActorAt(i);
            if (Eligible(a)) words += Stride(*a);
        }
        if (!words || words > BaseBudget / 8) { Clear(); return; }
        if (f.data.capacity() < words || f.data.capacity() > words * 2)
            std::vector<uint16_t>(words).swap(f.data);
        else f.data.resize(words);
        f.actors.reserve(world.GetActorCount());
        f.shared = 0;
        for (size_t i = 0; i < f.snowmen.size(); ++i) {
            const auto* last = frames.empty() ? nullptr : &frames.back().snowmen;
            if (!last || std::find(last->begin(), last->end(), f.snowmen[i]) == last->end()) f.shared += f.snowmen[i]->Bytes();
        }
        size_t offset = 0;
        for (int i = 0; i < world.GetActorCount(); ++i) {
            const auto* a = world.GetActorAt(i);
            if (!Eligible(a)) continue;
            const size_t had = f.actors.size();
            Pack(f, a, offset);
            if (f.actors.size() > had) RecordLooks(f, *a, f.actors.back().looks);
            offset += Stride(*a);
        }
        for (const auto& d : world.GetDummies()) {
            const auto* host = world.GetActorAt(d.actorIdx);
            f.dummies.push_back({d.id, d.seatSlot, host ? host->ar_instance_id : ACTORINSTANCEID_INVALID,
                d.ejected, d.ragdollInCabin, {d.handOff[0], d.handOff[1], d.shock}, d.headFwd, d.headUp, d.pos});
        }
        for (const auto& t : world.GetTethers()) {
            if (!t.active || t.broken || t.invisible) continue;
            const auto* a = world.GetActorAt(t.actorA);
            if (!a || t.nodeA < 0 || t.nodeA >= a->ar_num_nodes) continue;
            auto bpos = t.worldAnchorB;
            auto target = ACTORINSTANCEID_INVALID;
            if (t.actorB >= 0) {
                const auto* b = world.GetActorAt(t.actorB);
                if (!b || t.nodeB < 0 || t.nodeB >= b->ar_num_nodes) continue;
                target = b->ar_instance_id;
                bpos = b->ar_nodes[t.nodeB].AbsPosition;
            }
            f.links.push_back({t.id, t.kind, a->ar_instance_id, target, a->ar_nodes[t.nodeA].AbsPosition, bpos});
        }
        f.cables = world.GetActiveRopeCables();
        const size_t bytes = f.Bytes();
        if (bytes > BaseBudget / 4) { Clear(); return; }
        // Size the cadence for all vehicles combined, including traffic.
        const double period = seconds / (std::min(MaxFrames(), Budget() / bytes) - 3);
        if (!end) nextTime = frames.empty() || interval != period ? clock + period : std::max(nextTime + period, clock);
        interval = period;
        while (used + bytes > Budget()) {
            Leave(frames.front(), &world);
            used -= frames.front().Bytes();
            frames.pop_front();
        }
        used += bytes;
        frames.push_back(std::move(f));
        sealed = end;
    }

    // Only called with at least two samples, after syncing the worker.
    Cursor Seek(double seconds) const {
        const double t = frames.back().time - Duration() + std::clamp(seconds, 0., Duration());
        int lo = 0, hi = Count() - 1;
        while (hi - lo > 1) {
            int mid = (hi + lo) / 2;
            if (frames[mid].time <= t) lo = mid; else hi = mid;
        }
        const auto& l = frames[lo];
        const auto& r = frames[hi];
        return {l, r, float(std::clamp((t-l.time) / (r.time-l.time), 0., 1.))};
    }

private:
    // AI traffic uses NETWORKED_OK for kinematic motion even in solo play.
    static bool Eligible(const Actor* a) {
        return a && (!a->IsNetworked() || a->m_traffic) && a->ar_num_nodes > 0;
    }
    static size_t Stride(const Actor& a) {
        const size_t wheels = a.ar_wheel_shredded.size();
        return 3ull * a.ar_num_nodes + wheels + (size_t(a.ar_num_nodes) + 2*a.ar_num_beams + 2*wheels + 15) / 16;
    }
    static void Pack(Frame& f, const Actor* a, size_t offset)
    {
        const int nodes = a->ar_num_nodes, beams = a->ar_num_beams, wheels = int(a->ar_wheel_shredded.size());
        const auto stride = Stride(*a);
        const bool lite = a->IsLitePhysicsActive();
        const auto center = a->GetOrbitCenter();
        float extent = 1.f;
        for (int i = 0; i < nodes; ++i) {
            const auto v = a->ar_nodes[i].AbsPosition - center;
            if (!std::isfinite(v.x) || !std::isfinite(v.y) || !std::isfinite(v.z)) return;
            extent = std::max({extent, std::abs(v.x), std::abs(v.y), std::abs(v.z)});
        }
        const float unit = extent / 32766.f;
        const float scale = 1.f / unit;
        uint16_t* p = f.data.data() + offset;
        auto pack = [scale](float x) { return uint16_t(x * scale + 32768.5f); };
        auto spin = p + 3 * nodes;
        auto flags = spin + wheels;
        std::fill(flags, p + stride, uint16_t(0));
        auto mark = [flags](int i) { flags[i >> 4] |= uint16_t(1u << (i & 15)); };
        for (int i = 0; i < nodes; ++i) {
            const auto v = a->ar_nodes[i].AbsPosition - center;
            *p++ = pack(v.x); *p++ = pack(v.y); *p++ = pack(v.z);
            if (a->ar_nodes[i].nd_damaged) mark(i);
        }
        int broken = 0;
        for (int i = 0; i < beams; ++i) {
            if (a->ar_beams[i].bm_broken) { mark(nodes+i); ++broken; }
            if (a->ar_beams[i].bm_disabled) mark(nodes+beams+2*wheels+i);
        }
        for (int i = 0; i < wheels; ++i) {
            if (a->ar_wheel_shredded[i]) mark(nodes+beams+i);
            if (a->ar_wheels[i].wh_is_detached) mark(nodes+beams+wheels+i);
            const auto& w = a->ar_wheels[i];
            float omega = w.wh_speed / std::max(0.04f, w.wh_radius);
            // Positive spin about the vector from hub 1 to hub 0.
            if (lite && w.wh_axis_node_0 && w.wh_axis_node_1) {
                const auto axis = w.wh_axis_node_0->AbsPosition - w.wh_axis_node_1->AbsPosition;
                if (axis.crossProduct(a->GetUp()).dotProduct(a->GetDirection()) < 0.f) omega = -omega;
            } else if (w.wh_propulsed != WheelPropulsion::BACKWARD) omega = -omega;
            spin[i] = std::isfinite(omega) ? uint16_t(std::clamp(omega * 16.f, -32767.f, 32767.f) + 32768.f) : 32768;
        }
        f.actors.push_back({f.time, center, unit, a->GetSpeedKmh(), a->m_user_throttle, a->m_user_brake,
            a->ar_hydro_dir_state, a->GetSlipAngleDeg(), broken, a->ar_parking_brake, lite, a->m_traffic,
            a->ar_instance_id, nodes, beams, wheels, offset, {}, {}});
        // Record control data only. Reuse the game's vehicle samples at playback.
        auto& sound = f.actors.back().sound;
        sound.trafficDriving = a->m_traffic && a->IsNetworked();
        if (!sound.trafficDriving) sound.tires.Observe(*a);
        sound.wheelSpeed = std::abs(a->ar_wheel_speed) * 3.6f;
        sound.deformed = a->GetDeformedBeamCount();
        sound.fire = a->ar_fire_intensity;
        sound.seized = a->ar_engine_seized;
        sound.contact = a->HasIgnitionContact();
        sound.blinker = a->GetBlinkerMode() && a->GetBlinkerPhase();
        if (a->ar_engine) {
            sound.rpm = a->ar_engine->getRPM();
            sound.turbo = a->ar_engine->getTurboRPM();
            sound.gear = a->ar_engine->getGear();
            sound.running = a->IsEngineRunning();
            sound.starter = a->IsStarterActive();
        }
        for (const auto& pair : a->ar_command_pairs)
            if (a->GetCommandPairMovingDir(pair)) { sound.hydraulics = true; break; }
    }

    // Lamps and dirt mostly stay as they were: frames share them.
    void RecordLooks(Frame& f, const Actor& a, Looks& l) const
    {
        const Sample* last = nullptr;
        if (!frames.empty())
            for (const auto& s : frames.back().actors) if (s.id == a.ar_instance_id) { last = &s; break; }
        std::vector<uint8_t> out(a.ar_flares.size());
        for (size_t i = 0; i < out.size(); ++i) out[i] = uint8_t(std::clamp(a.GetFlareIntensity(i), 0.f, 1.f) * 255.f + .5f);
        if (last && last->looks.flares && *last->looks.flares == out) l.flares = last->looks.flares;
        else {
            f.shared += out.size() + 64;
            l.flares = std::make_shared<const std::vector<uint8_t>>(std::move(out));
        }
        for (const auto& fb : a.ar_flexbodies) l.paintRevision += fb.ScrapeRevision();
        if (last && last->looks.paintRevision == l.paintRevision)
            l.marks = last->looks.marks;
        else if (l.paintRevision) {
            std::vector<Mark> marks;
            auto byte = [](float x) { return uint8_t(std::clamp(x, 0.f, 1.f)*255.f + .5f); };
            for (size_t i = 0; i < a.ar_flexbodies.size(); ++i) {
                const auto& fb = a.ar_flexbodies[i];
                const auto& strength = fb.GetScrapeAlphas();
                const auto& dir = fb.GetScrapeDirs();
                for (size_t j = 0; j < strength.size(); ++j) {
                    if (strength[j] < 0.002f) continue;
                    marks.push_back({uint32_t(i), uint32_t(j), byte(strength[j]),
                                     byte(.5f + .5f*dir[j].x), byte(.5f + .5f*dir[j].y)});
                }
            }
            if (!marks.empty()) {
                f.shared += marks.capacity()*sizeof(Mark) + 64;
                l.marks = std::make_shared<const std::vector<Mark>>(std::move(marks));
            }
        }
        l.airbags = a.ar_airbags;
        if (a.ar_dirt) l.dirt = a.ar_dirt->Shown();
        if (l.dirt && !(last && last->looks.dirt == l.dirt)) f.shared += l.dirt->cells.size() + l.dirt->wet.size() + 128;
        if (a.ar_windscreen) {
            l.wipe = a.ar_windscreen->Now();
            l.glassAge = last ? last->looks.glassAge + float(f.time - last->time) : 0.f;
            const uint32_t jumps = last ? last->looks.wipe.jumps : l.wipe.jumps;
            const bool woke = last && last->looks.wipe.idle && !l.wipe.idle;
            if (!last || woke || (!l.wipe.idle && l.glassAge > 2.f) || (jumps != l.wipe.jumps && l.glassAge > 0.2f)) {
                l.glass = a.ar_windscreen->Keep();
                l.glassAge = 0.f;
                f.shared += l.glass->cells.size() + 64;
            } else if (jumps != l.wipe.jumps) l.wipe.jumps = jumps;        // still to come
        }
        l.brake = a.ar_brake;
        l.beaconTimer = a.ar_beacon_timer;
        l.headlight = a.ar_headlight_mode;
        l.headlights = a.ar_headlights_on;
        l.fog = a.ar_fog_lights_on;
        l.beacons = a.ar_beacons_on;
        l.blinker = a.ar_blinker_mode;
        l.phase = a.ar_blinker_phase;
        l.trailerPower = a.ar_trailer_has_power;
        l.trailerReverse = a.ar_trailer_reverse_light;
        l.washed = a.ar_wash > 0.f;
    }
    // Puts the lamps, the instruments and the engine of that moment into the actor. Calling it again with what it returned
    // brings the present back.
    struct Instruments { Looks looks; float rpm = 0.f, acc = 0.f, wheelSpeed = 0.f; int gear = 0; bool running = false, contact = false, handbrake = false; };
    static Instruments Swap(Actor& a, const Instruments& want, std::vector<float>& flares)
    {
        Instruments was;
        was.wheelSpeed = a.ar_wheel_speed;
        was.handbrake = a.ar_parking_brake;
        a.ar_wheel_speed = want.wheelSpeed;
        a.ar_parking_brake = want.handbrake;
        if (auto* e = a.ar_engine.get()) {
            was.rpm = e->getRPM(); was.acc = e->getAcc(); was.gear = e->getGear(); was.running = e->isRunning(); was.contact = e->hasContact();
            e->pushNetworkState(want.rpm, want.acc, want.gear, want.running, want.contact);
        }
        auto swap = [](auto& live, const auto& next, auto& keep) { keep = live; live = next; };
        swap(a.ar_brake, want.looks.brake, was.looks.brake);
        swap(a.ar_beacon_timer, want.looks.beaconTimer, was.looks.beaconTimer);
        swap(a.ar_headlight_mode, want.looks.headlight, was.looks.headlight);
        swap(a.ar_headlights_on, want.looks.headlights, was.looks.headlights);
        swap(a.ar_fog_lights_on, want.looks.fog, was.looks.fog);
        swap(a.ar_beacons_on, want.looks.beacons, was.looks.beacons);
        swap(a.ar_blinker_mode, want.looks.blinker, was.looks.blinker);
        swap(a.ar_blinker_phase, want.looks.phase, was.looks.phase);
        swap(a.ar_trailer_has_power, want.looks.trailerPower, was.looks.trailerPower);
        swap(a.ar_trailer_reverse_light, want.looks.trailerReverse, was.looks.trailerReverse);
        // Lamps as numbers: what is live is finer than what is recorded.
        std::vector<float> live(a.ar_flare_rt.size());
        for (size_t i = 0; i < live.size(); ++i) {
            live[i] = a.ar_flare_rt[i].intensity;
            if (i < flares.size()) a.ar_flare_rt[i].intensity = flares[i];
        }
        flares = std::move(live);
        return was;
    }

    // --- windscreens
    struct Glass { ActorInstanceID_t id; double time; std::shared_ptr<Windscreen> w; };
    /// A frame falls out of the history: what the glass was like then, for the frames up to the next picture.
    void Leave(const Frame& f, const RoRWorld* world)
    {
        for (const auto& s : f.actors) {
            auto it = std::find_if(tails.begin(), tails.end(), [&](const Glass& g) { return g.id == s.id; });
            if (it == tails.end()) {
                const Actor* a = nullptr;
                for (int i = 0; world && i < world->GetActorCount(); ++i)
                    if (world->GetActorAt(i)->ar_instance_id == s.id) a = world->GetActorAt(i);
                if (!a || !a->ar_windscreen) continue;
                tails.push_back({ s.id, f.time, std::make_shared<Windscreen>(*a->ar_windscreen) });
                it = tails.end() - 1;
                it->w->Clean();
            }
            Go(*it, s);
        }
        if (tails.size() > 32) tails.erase(tails.begin());
    }
    static void Go(Glass& g, const Sample& s)
    {
        g.w->Follow(s.looks.wipe, float(std::clamp(s.time - g.time, 0., 0.5)));
        if (s.looks.glass) g.w->Restore(s.looks.glass.get());
        g.time = s.time;
    }
    /// The windscreen as it was at the cursor.
    std::shared_ptr<Windscreen> GlassAt(const Actor& a, const Cursor& cursor, float u)
    {
        if (!a.ar_windscreen) return nullptr;
        const double t = cursor.left.time + u * (cursor.right.time - cursor.left.time);
        auto it = std::find_if(shown.begin(), shown.end(), [&](const Glass& g) { return g.id == a.ar_instance_id; });
        if (it == shown.end()) {
            shown.push_back({ a.ar_instance_id, 1e300, std::make_shared<Windscreen>(*a.ar_windscreen) });
            it = shown.end() - 1;
        }
        int at = 0;
        for (int lo = 0, hi = Count() - 1; lo <= hi;) {
            const int mid = (lo + hi) / 2;
            if (frames[mid].time <= cursor.left.time) { at = mid; lo = mid + 1; } else hi = mid - 1;
        }
        int from = at;
        while (from > 0) { const auto* s = frames[from].Find(a); if (!s || s->looks.glass) break; --from; }
        if (it->time > t || it->time < frames[from].time) {
            const auto tail = std::find_if(tails.begin(), tails.end(), [&](const Glass& g) { return g.id == a.ar_instance_id; });
            const auto* s = frames[from].Find(a);
            const bool own = s && !s->looks.glass && tail != tails.end();
            *it->w = own ? *tail->w : *a.ar_windscreen;
            if (!own) it->w->Clean();
            it->w->SetPhase(s ? s->looks.wipe.phase : 0.f);
            it->time = own ? tail->time : frames[from].time;
            if (s) Go(*it, *s);
        }
        for (int i = from + 1; i <= at; ++i)
            if (frames[i].time > it->time) if (const auto* s = frames[i].Find(a)) Go(*it, *s);
        const auto *l = cursor.left.Find(a), *r = cursor.right.Find(a);
        if (l && r && u > 0.f && t > it->time) {
            Windscreen::Moment m = r->looks.wipe;
            const float p0 = l->looks.wipe.phase, p1 = m.phase + (m.phase < p0 ? 1.f : 0.f);
            m.phase = std::fmod(p0 + (p1 - p0) * u, 1.f);
            m.spray = l->looks.wipe.spray + (m.spray - l->looks.wipe.spray) * u;
            m.flow = l->looks.wipe.flow + (m.flow - l->looks.wipe.flow) * u;
            m.side = l->looks.wipe.side + (m.side - l->looks.wipe.side) * u;
            it->w->Follow(m, float(t - it->time));
            it->time = t;
        }
        return it->w;
    }

public:
    // The slot index can change when a car is deleted. Match the instance ID
    // and topology, never a recycled index or an old Actor pointer.
    template<class Render>
    bool Preview(Actor& a, const Cursor& cursor, Render render)
    {
        const auto* l = cursor.left.Find(a);
        const auto* r = cursor.right.Find(a);
        float u = cursor.fraction;
        if (!l && (u < 1.f || !r)) return false;
        const Frame& src = l ? cursor.left : cursor.right;
        if (!l) l = r;
        if (!r) r = l;
        const auto& left = *l;
        const auto& right = *r;
        const int nodes = left.nodes, beams = left.beams, wheels = left.wheels;
        const uint16_t* p = src.data.data() + left.offset;
        const uint16_t* q = r == l ? p : cursor.right.data.data() + right.offset;
        // A recycled AI car jumps to a new road. Never fly it across the map.
        if (u < 1.f && left.traffic && left.center.squaredDistance(right.center) > 144.f) u = 0.f;
        const auto flags = (u < 1.f ? p : q) + nodes*3 + wheels;
        auto marked = [flags](int i) { return bool(flags[i >> 4] & (1u << (i & 15))); };
        auto mix = [u](float x, float y) { return x + u * (y - x); };
        Sample pose = u < 1.f ? left : right;
        pose.center = left.center + u * (right.center - left.center);
        auto& bags = pose.looks.airbags;
        if (right.looks.airbags.mask && !left.looks.airbags.mask)
        {
            // Recover the inflation between samples, even at 20 fps.
            const float age = right.looks.airbags.age - (1.f - u) * float(right.time - left.time);
            if (age >= 0.f) bags = {right.looks.airbags.mask, age};
        }
        else if (left.looks.airbags.mask && left.looks.airbags.mask == right.looks.airbags.mask)
            bags.age = mix(left.looks.airbags.age, right.looks.airbags.age);
        pose.speed = mix(left.speed, right.speed);
        pose.sound.rpm = mix(left.sound.rpm, right.sound.rpm);
        pose.sound.turbo = mix(left.sound.turbo, right.sound.turbo);
        pose.sound.wheelSpeed = mix(left.sound.wheelSpeed, right.sound.wheelSpeed);
        pose.sound.tires.slip = mix(left.sound.tires.slip, right.sound.tires.slip);
        pose.steer = mix(left.steer, right.steer);
        pose.throttle = mix(left.throttle, right.throttle);
        pose.brake = mix(left.brake, right.brake);
        pose.slip = left.slip + u * std::remainder(right.slip - left.slip, 360.f);
        liveNodes.resize(nodes);
        liveFlags.resize(beams + 2*wheels);
        for (int i = 0; i < nodes; ++i) {
            auto& n = a.ar_nodes[i];
            liveNodes[i] = {n.AbsPosition, n.RelPosition, n.nd_damaged};
            auto axis = [&](int j) {
                int k = i * 3 + j;
                return mix((p[k]-32768)*left.unit, (q[k]-32768)*right.unit);
            };
            n.AbsPosition = pose.center + Ogre::Vector3(axis(0), axis(1), axis(2));
            n.RelPosition = n.AbsPosition - a.ar_origin;
            n.nd_damaged = marked(i);
        }
        if (u > 0.f && u < 1.f)
            InterpolateWheels(a, left, right, p, q, u, pose.center);
        const auto position = a.GetPosition();
        a.CalculateAveragePosition();
        for (int i = 0; i < beams; ++i) {
            liveFlags[i] = a.ar_beams[i].bm_broken | (a.ar_beams[i].bm_disabled << 1);
            a.ar_beams[i].bm_disabled = marked(nodes+beams+2*wheels+i);
            a.ar_beams[i].bm_broken = marked(nodes+i);
        }
        for (int i = 0; i < wheels; ++i) {
            liveFlags[beams+i] = a.ar_wheel_shredded[i];
            a.ar_wheel_shredded[i] = marked(nodes+beams+i);
            liveFlags[beams+wheels+i] = a.ar_wheels[i].wh_is_detached;
            a.ar_wheels[i].wh_is_detached = marked(nodes+beams+wheels+i);
        }
        float steer = a.ar_hydro_dir_state;
        a.ar_hydro_dir_state = pose.steer;
        std::vector<float> lamps;
        if (pose.looks.flares) for (uint8_t v : *pose.looks.flares) lamps.push_back(v / 255.f);
        Instruments then;
        then.looks = pose.looks;
        then.rpm = pose.sound.rpm; then.acc = pose.throttle; then.gear = pose.sound.gear;
        then.running = pose.sound.running; then.contact = pose.sound.contact;
        then.wheelSpeed = pose.sound.wheelSpeed / 3.6f; then.handbrake = pose.handbrake;
        const Instruments now = Swap(a, then, lamps);
        liveClarity.clear();
        for (const auto& lamp : a.ar_flare_rt) liveClarity.push_back(lamp.clarity);
        if (a.ar_dirt || pose.looks.dirt) (a.ar_dirt ? *a.ar_dirt : BodyDirt(a)).ShadeLamps(a, pose.looks.dirt.get());
        const auto glass = a.ar_windscreen;
        if (glass) a.ar_windscreen = GlassAt(a, cursor, u);
        render(pose);
        a.ar_windscreen = glass;
        for (size_t i = 0; i < liveClarity.size(); ++i) a.ar_flare_rt[i].clarity = liveClarity[i];
        Swap(a, now, lamps);
        a.PoseAt(position);
        a.ar_hydro_dir_state = steer;
        for (int i = 0; i < wheels; ++i) {
            a.ar_wheel_shredded[i] = liveFlags[beams+i];
            a.ar_wheels[i].wh_is_detached = liveFlags[beams+wheels+i];
        }
        for (int i = 0; i < beams; ++i) {
            a.ar_beams[i].bm_broken = liveFlags[i] & 1;
            a.ar_beams[i].bm_disabled = liveFlags[i] >> 1;
        }
        for (int i = 0; i < nodes; ++i) {
            auto& n = a.ar_nodes[i];
            n.AbsPosition = liveNodes[i].abs;
            n.RelPosition = liveNodes[i].rel;
            n.nd_damaged = liveNodes[i].damaged;
        }
        return true;
    }
private:
    // A straight chord between opposite tyre samples would collapse the
    // wheel into its axle. Align both rings to the playback angle first.
    void InterpolateWheels(Actor& a, const Sample& l, const Sample& r,
                           const uint16_t* p, const uint16_t* q, float u, Ogre::Vector3 center) const
    {
        using Ogre::Vector3;
        auto at = [](const uint16_t* data, float unit, int index) {
            const auto* v = data + index * 3;
            return Vector3((v[0]-32768)*unit, (v[1]-32768)*unit, (v[2]-32768)*unit);
        };
        for (int i = 0; i < int(a.ar_wheel_shredded.size()); ++i) {
            const auto& w = a.ar_wheels[i];
            if (!w.wh_axis_node_0 || !w.wh_axis_node_1 || !w.wh_num_nodes || !w.wh_nodes[0]) continue;
            const int hub = w.wh_axis_node_0->pos;
            const Vector3 axis = (w.wh_axis_node_0->AbsPosition - w.wh_axis_node_1->AbsPosition).normalisedCopy();
            const auto lp = at(p, l.unit, hub), rp = at(q, r.unit, hub);
            const auto x = at(p, l.unit, w.wh_nodes[0]->pos) - lp;
            const auto y = at(q, r.unit, w.wh_nodes[0]->pos) - rp;
            if (axis.squaredLength() < .9f) continue;
            const float arc = std::atan2(axis.dotProduct(x.crossProduct(y)),
                                        x.dotProduct(y) - x.dotProduct(axis)*y.dotProduct(axis));
            const int k = l.nodes*3 + i;
            const float expected = float(r.time - l.time) * (int(p[k]) + int(q[k]) - 65536) / 32.f;
            const float angle = expected + std::remainder(arc - expected, 6.2831853f);
            const Ogre::Quaternion from(Ogre::Radian(u * angle), axis);
            const Ogre::Quaternion to(Ogre::Radian((u - 1.f) * angle), axis);
            const auto origin = center + lp + u * (rp - lp);
            auto ring = [&](node_t* n) {
                if (!n) return;
                const auto v = from * (at(p, l.unit, n->pos) - lp);
                const auto z = to * (at(q, r.unit, n->pos) - rp);
                n->AbsPosition = origin + v + u * (z - v);
                n->RelPosition = n->AbsPosition - a.ar_origin;
            };
            for (int j = 0; j < w.wh_num_nodes; ++j) ring(w.wh_nodes[j]);
            for (int j = 0; j < w.wh_num_rim_nodes; ++j) ring(w.wh_rim_nodes[j]);
        }
    }

    struct LiveNode { Ogre::Vector3 abs, rel; bool damaged; };
    std::vector<LiveNode> liveNodes;
    std::vector<uint8_t> liveFlags;
    std::vector<float> liveClarity;
    std::vector<Glass> tails, shown;
    std::deque<Frame> frames;
    uint64_t generation = 0;
    std::vector<SnowField::Change> carry, carryMud;
    size_t used = 0;
    double seconds = MinSeconds;
    bool sealed = false;
    double clock = 0, nextTime = 0, interval = .05;
};
}
