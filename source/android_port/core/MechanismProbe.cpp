/*
    This source file is part of Rixof (Rigs of Rods Android/Godot port)

    Rigs of Rods is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License version 3, as
    published by the Free Software Foundation.
*/

#include "MechanismProbe.h"

#include "RoRActor.h"

#include <algorithm>
#include <chrono>
#include <cmath>
#include <map>
#include <memory>
#include <thread>

using namespace Ogre;

namespace RoR {

namespace {

// Rigid transform x -> q * (x - ca) + cb
struct RigidFit
{
    Quaternion q = Quaternion::IDENTITY;
    Vector3 ca = Vector3::ZERO;
    Vector3 cb = Vector3::ZERO;
    bool valid = false;

    Vector3 Inverse(const Vector3& y) const { return q.Inverse() * (y - cb) + ca; }
};

// Largest-eigenvalue eigenvector of a symmetric 4x4 matrix (cyclic Jacobi).
void MaxEigenvector4(double a[4][4], double out[4])
{
    double v[4][4] = {{1, 0, 0, 0}, {0, 1, 0, 0}, {0, 0, 1, 0}, {0, 0, 0, 1}};
    for (int sweep = 0; sweep < 24; ++sweep)
    {
        double off = 0.0;
        for (int p = 0; p < 4; ++p)
            for (int q = p + 1; q < 4; ++q) off += a[p][q] * a[p][q];
        if (off < 1e-22) break;
        for (int p = 0; p < 4; ++p)
        {
            for (int q = p + 1; q < 4; ++q)
            {
                if (std::fabs(a[p][q]) < 1e-30) continue;
                const double theta = (a[q][q] - a[p][p]) / (2.0 * a[p][q]);
                const double t = (theta >= 0 ? 1.0 : -1.0) / (std::fabs(theta) + std::sqrt(theta * theta + 1.0));
                const double c = 1.0 / std::sqrt(t * t + 1.0), s = t * c;
                for (int k = 0; k < 4; ++k)
                {
                    const double akp = a[k][p], akq = a[k][q];
                    a[k][p] = c * akp - s * akq;
                    a[k][q] = s * akp + c * akq;
                }
                for (int k = 0; k < 4; ++k)
                {
                    const double apk = a[p][k], aqk = a[q][k];
                    a[p][k] = c * apk - s * aqk;
                    a[q][k] = s * apk + c * aqk;
                }
                for (int k = 0; k < 4; ++k)
                {
                    const double vkp = v[k][p], vkq = v[k][q];
                    v[k][p] = c * vkp - s * vkq;
                    v[k][q] = s * vkp + c * vkq;
                }
            }
        }
    }
    int best = 0;
    for (int i = 1; i < 4; ++i)
        if (a[i][i] > a[best][best]) best = i;
    for (int k = 0; k < 4; ++k) out[k] = v[k][best];
}

// Horn's closed-form absolute orientation: best rigid transform mapping A[idx] onto B[idx].
RigidFit FitRigid(const std::vector<Vector3>& A, const std::vector<Vector3>& B, const std::vector<int>& idx)
{
    RigidFit f;
    if (idx.empty()) return f;
    double ca[3] = {0, 0, 0}, cb[3] = {0, 0, 0};
    for (int i : idx)
    {
        ca[0] += A[i].x; ca[1] += A[i].y; ca[2] += A[i].z;
        cb[0] += B[i].x; cb[1] += B[i].y; cb[2] += B[i].z;
    }
    const double n = static_cast<double>(idx.size());
    for (int k = 0; k < 3; ++k) { ca[k] /= n; cb[k] /= n; }
    f.ca = Vector3(static_cast<float>(ca[0]), static_cast<float>(ca[1]), static_cast<float>(ca[2]));
    f.cb = Vector3(static_cast<float>(cb[0]), static_cast<float>(cb[1]), static_cast<float>(cb[2]));
    if (idx.size() < 3) { f.valid = true; return f; }
    double S[3][3] = {{0, 0, 0}, {0, 0, 0}, {0, 0, 0}};
    for (int i : idx)
    {
        const double a[3] = {A[i].x - ca[0], A[i].y - ca[1], A[i].z - ca[2]};
        const double b[3] = {B[i].x - cb[0], B[i].y - cb[1], B[i].z - cb[2]};
        for (int r = 0; r < 3; ++r)
            for (int c = 0; c < 3; ++c) S[r][c] += a[r] * b[c];
    }
    const double Sxx = S[0][0], Sxy = S[0][1], Sxz = S[0][2];
    const double Syx = S[1][0], Syy = S[1][1], Syz = S[1][2];
    const double Szx = S[2][0], Szy = S[2][1], Szz = S[2][2];
    double N[4][4] = {
        {Sxx + Syy + Szz, Syz - Szy, Szx - Sxz, Sxy - Syx},
        {Syz - Szy, Sxx - Syy - Szz, Sxy + Syx, Szx + Sxz},
        {Szx - Sxz, Sxy + Syx, -Sxx + Syy - Szz, Syz + Szy},
        {Sxy - Syx, Szx + Sxz, Syz + Szy, -Sxx - Syy + Szz},
    };
    double e[4];
    MaxEigenvector4(N, e);
    f.q = Quaternion(static_cast<float>(e[0]), static_cast<float>(e[1]), static_cast<float>(e[2]), static_cast<float>(e[3]));
    if (f.q.normalise() < 1e-6f) f.q = Quaternion::IDENTITY;
    if (f.q.w < 0.0f) f.q = Quaternion(-f.q.w, -f.q.x, -f.q.y, -f.q.z);
    f.valid = true;
    return f;
}

// Rotation vector (axis * angle, radians) of a unit quaternion.
Vector3 RotationVector(const Quaternion& q)
{
    const Vector3 v(q.x, q.y, q.z);
    const float s = v.length();
    if (s < 1e-9f) return Vector3::ZERO;
    const float ang = 2.0f * std::atan2(s, q.w);
    return v * (ang / s);
}

// Base-chassis fit with iterative outlier trimming: moving parts inside the candidate set (track chains,
// outrigger feet) are rejected because most of the candidate nodes stay put.
RigidFit FitBase(const std::vector<Vector3>& P0, const std::vector<Vector3>& P, const std::vector<int>& base)
{
    std::vector<int> cur = base;
    RigidFit f = FitRigid(P0, P, cur);
    std::vector<float> res;
    for (int it = 0; it < 3 && f.valid; ++it)
    {
        res.clear();
        for (int i : base)
            res.push_back((f.q * (P0[i] - f.ca) + f.cb).distance(P[i]));
        std::vector<float> sorted = res;
        std::nth_element(sorted.begin(), sorted.begin() + sorted.size() / 2, sorted.end());
        const float med = sorted[sorted.size() / 2];
        const float lim = std::max(0.002f, 3.0f * med);
        std::vector<int> keep;
        for (size_t k = 0; k < base.size(); ++k)
            if (res[k] <= lim) keep.push_back(base[k]);
        if (keep.size() < 4 || keep.size() == cur.size()) break;
        cur.swap(keep);
        f = FitRigid(P0, P, cur);
    }
    return f;
}

bool Finite(const Vector3& v) { return std::isfinite(v.x) && std::isfinite(v.y) && std::isfinite(v.z); }

// Measurement frame and node sets of an actor pose
struct ProbeFrame
{
    Vector3 up, fwd, right, centre, slewRef;
    std::vector<int> base, ground, all;
};

ProbeFrame MakeFrame(const Actor& a, const std::vector<Vector3>& P0, const Vector3& up, const Vector3& fwd)
{
    ProbeFrame F;
    const int nn = a.ar_num_nodes;
    F.up = up;
    F.fwd = fwd;
    F.right = fwd.crossProduct(up).normalisedCopy();
    float minH = 1e30f, maxH = -1e30f;
    for (int i = 0; i < nn; ++i)
    {
        if (a.ar_nodes[i].nd_cinecam_node) continue;
        const float h = P0[i].dotProduct(up);
        maxH = std::max(maxH, h);
        if (!a.ar_nodes[i].nd_no_ground_contact) minH = std::min(minH, h);
    }
    if (minH > maxH) minH = maxH;
    const float range = std::max(0.0f, maxH - minH);
    for (int i = 0; i < nn; ++i)
    {
        if (a.ar_nodes[i].nd_cinecam_node) continue;
        F.all.push_back(i);
        const float h = P0[i].dotProduct(up) - minH;
        if (h <= std::max(0.4f, 0.3f * range)) F.base.push_back(i);
        if (h <= std::max(0.15f, 0.08f * range) && !a.ar_nodes[i].nd_no_ground_contact) F.ground.push_back(i);
    }
    if (F.base.size() < 8) F.base = F.all;

    // Vehicle centre (lateral reference) and default reach centre (cab / camera node)
    F.centre = Vector3::ZERO;
    for (int i : F.all) F.centre += P0[i];
    F.centre /= static_cast<float>(std::max<size_t>(1, F.all.size()));
    F.slewRef = (a.ar_main_camera_node_pos < nn) ? P0[a.ar_main_camera_node_pos] : F.centre;
    // Slew axis: the first rotator whose axis is (nearly) vertical
    for (int r = 0; r < a.ar_num_rotators; ++r)
    {
        const rotator_t& ro = a.ar_rotators[r];
        if (ro.axis1 >= nn || ro.axis2 >= nn) continue;
        Vector3 ax = P0[ro.axis2] - P0[ro.axis1];
        if (ax.squaredLength() < 1e-6f) continue;
        ax.normalise();
        if (std::fabs(ax.dotProduct(up)) > 0.85f) { F.slewRef = P0[ro.axis1]; break; }
    }
    return F;
}

// Direction metrics of displacements D (base frame, node rest positions A) over tw seconds
void MeasureDir(const ProbeFrame& F, const std::vector<Vector3>& A, const std::vector<Vector3>& D, float tw, float minDisp,
                MechanismProbeDir& out)
{
    auto horiz = [&](const Vector3& v) { return v - F.up * v.dotProduct(F.up); };
    float maxD = 0.0f;
    for (int i : F.all) maxD = std::max(maxD, D[i].length());
    if (!std::isfinite(maxD) || tw <= 0.0f) return;
    out.magnitude = maxD / tw;
    if (maxD < minDisp) return;
    out.moved = true;
    std::vector<int> top, mov;
    for (int i : F.all)
    {
        const float d = D[i].length();
        if (d >= 0.6f * maxD) top.push_back(i);
        if (d >= std::max(0.002f, 0.25f * maxD)) mov.push_back(i);
    }
    std::vector<Vector3> B(A.size());
    for (int i : F.all) B[i] = A[i] + D[i];
    Vector3 dm = Vector3::ZERO;
    float dReach = 0.0f, dExt = 0.0f;
    for (int i : top)
    {
        dm += D[i];
        dReach += horiz(B[i] - F.slewRef).length() - horiz(A[i] - F.slewRef).length();
        dExt += B[i].distance(F.centre) - A[i].distance(F.centre);
    }
    const float nt = static_cast<float>(top.size());
    dm /= nt;
    out.up = dm.dotProduct(F.up) / tw;
    out.forward = dm.dotProduct(F.fwd) / tw;
    out.lateral = dm.dotProduct(F.right) / tw;
    out.reach = dReach / nt / tw;
    out.extend = dExt / nt / tw;

    if (mov.size() >= 3)
    {
        const RigidFit fm = FitRigid(A, B, mov);
        const Vector3 rv = RotationVector(fm.q) * (57.29578f / tw);
        out.yaw = rv.dotProduct(F.up);
        Vector3 rdir = horiz(fm.ca - F.slewRef);
        if (rdir.squaredLength() < 1e-4f) rdir = F.fwd;
        rdir.normalise();
        out.pitch = rv.dotProduct(rdir.crossProduct(F.up));
        float sa = 0.0f, sb = 0.0f;
        for (int i : mov)
        {
            sa += A[i].distance(fm.ca);
            sb += B[i].distance(fm.cb);
        }
        out.spread = (sb - sa) / static_cast<float>(mov.size()) / tw;
    }

    float gf = 0.0f, gl = 0.0f;
    int gn = 0;
    for (int i : F.ground)
    {
        if (D[i].length() < std::max(0.002f, 0.25f * maxD)) continue;
        gf += D[i].dotProduct(F.fwd);
        gl += (A[i] - F.centre).dotProduct(F.right);
        ++gn;
    }
    if (gn >= 2)
    {
        out.drive = -gf / static_cast<float>(gn) / tw;
        out.side = gl / static_cast<float>(gn);
    }
}

} // namespace

MechanismProbeResult ProbeMechanisms(Actor& a, const MechanismProbeOptions& opt)
{
    const auto t0 = std::chrono::steady_clock::now();
    MechanismProbeResult res;
    res.pairs.resize(a.ar_command_pairs.size());
    for (size_t i = 0; i < a.ar_command_pairs.size(); ++i)
    {
        res.pairs[i].shortKey = a.ar_command_pairs[i].shortKey;
        res.pairs[i].longKey = a.ar_command_pairs[i].longKey;
    }
    auto finish = [&]() {
        res.ms = std::chrono::duration<float, std::milli>(std::chrono::steady_clock::now() - t0).count();
        return res;
    };
    const int nn = a.ar_num_nodes;
    if (nn < 3 || !a.ar_nodes) return finish();

    auto keyUsable = [&](int k) {
        return k >= 1 && k <= MAX_COMMANDS && (!a.ar_command_key[k].beams.empty() || !a.ar_command_key[k].rotators.empty());
    };
    bool any = false;
    for (size_t pi = 0; pi < a.ar_command_pairs.size(); ++pi)
    {
        const auto& cp = a.ar_command_pairs[pi];
        if (!opt.pairMask.empty() && (pi >= opt.pairMask.size() || !opt.pairMask[pi])) continue;
        if (!cp.is1Press && (keyUsable(cp.shortKey) || keyUsable(cp.longKey))) any = true;
    }
    res.ok = true;
    if (!any) return finish();

    // ---- frame & node sets (spawn pose)
    Vector3 up, fwd;
    a.ComputeSpawnFrame(up, fwd);
    std::vector<Vector3> P0(nn), Pb(nn);
    for (int i = 0; i < nn; ++i) P0[i] = a.ar_nodes[i].AbsPosition;
    const ProbeFrame F = MakeFrame(a, P0, up, fwd);
    const std::vector<int>& base = F.base;
    const std::vector<int>& all = F.all;

    // ---- run without the engine: hydraulics act as if the pump were primed at a constant rate (engine-driven
    // commands need a running engine since 1.5.0, but priming / RPM changes would disturb a zero-g measurement)
    a.ar_engine.reset();
    for (int k = 1; k <= MAX_COMMANDS; ++k)
        for (auto& cb : a.ar_command_key[k].beams) cb.cmb_needs_engine = false;
    for (int r = 0; r < a.ar_num_rotators; ++r) a.ar_rotators[r].needs_engine = false;
    a.ar_parking_brake = true;
    a.ar_physics_paused = false;
    a.ar_state = ActorState::LOCAL_SIMULATED;
    const float dt = PHYSICS_DT * std::max(1.0f, opt.stepScale);
    a.SetPhysicsStep(dt, false, false);
    int counter = 0;
    bool broken = false;
    auto step = [&](int n) {
        for (int s = 0; s < n && !broken; ++s)
        {
            ++counter;
            const bool doUpdate = counter >= 33;
            a.StepPhysics(nullptr, 0.0f, doUpdate, counter);
            if (doUpdate) counter = 0;
            ++res.steps;
        }
        for (int i = 0; i < nn && !broken; i += 7)
            if (!Finite(a.ar_nodes[i].AbsPosition)) broken = true;
    };
    auto snap = [&](std::vector<Vector3>& P) {
        for (int i = 0; i < nn; ++i)
        {
            P[i] = a.ar_nodes[i].AbsPosition;
            if (!Finite(P[i])) broken = true;
        }
    };

    // Direction only: no command-key inertia ramps (smoothcrane etc.)
    for (int k = 1; k <= MAX_COMMANDS; ++k)
    {
        a.ar_command_key[k].command_inertia = CmdKeyInertia();
        a.ar_command_key[k].rotator_inertia = CmdKeyInertia();
    }
    const int chunk = std::max(2, static_cast<int>(std::lround(opt.chunkSeconds / dt)));
    const int maxChunks = std::max(2, static_cast<int>(std::lround(opt.maxHoldSeconds / opt.chunkSeconds)));
    step(10);

    // Every key starts from the same full rest state (no carry-over of zero-g momentum or solver state)
    const std::vector<node_t> restNodes = a.ar_nodes_storage;
    const std::vector<beam_t> restBeams = a.ar_beams_storage;
    const std::vector<shock_t> restShocks = a.ar_shocks_storage;
    const std::vector<rotator_t> restRots = a.ar_rotators_storage;
    const std::vector<hydrobeam_t> restHydros = a.ar_hydros;
    std::vector<wheel_t> restWheels(a.ar_wheels, a.ar_wheels + a.ar_num_wheels);
    const Vector3 restOrigin = a.ar_origin;
    for (int i = 0; i < nn; ++i) P0[i] = a.ar_nodes[i].AbsPosition;
    auto restore = [&]() {
        a.ar_origin = restOrigin;
        std::copy(restNodes.begin(), restNodes.end(), a.ar_nodes_storage.begin());
        std::copy(restBeams.begin(), restBeams.end(), a.ar_beams_storage.begin());
        std::copy(restShocks.begin(), restShocks.end(), a.ar_shocks_storage.begin());
        std::copy(restRots.begin(), restRots.end(), a.ar_rotators_storage.begin());
        std::copy(restHydros.begin(), restHydros.end(), a.ar_hydros.begin());
        std::copy(restWheels.begin(), restWheels.end(), a.ar_wheels);
        counter = 0;
    };
    // Base-frame positions of the current state
    auto toBase = [&](std::vector<Vector3>& out) {
        snap(Pb);
        if (broken) return false;
        const RigidFit fb = FitBase(P0, Pb, base);
        if (!fb.valid) return false;
        for (int i : all) out[i] = fb.Inverse(Pb[i]);
        return true;
    };

    // Idle trajectory (zero-g settling of loose parts, sliding trays...) over the longest possible hold: subtracted
    // from every key, both for the stop criterion and for the metrics.
    std::vector<std::vector<Vector3>> idle(maxChunks + 1, std::vector<Vector3>(nn, Vector3::ZERO));
    restore();
    for (int c = 1; c <= maxChunks && !broken; ++c)
    {
        step(chunk);
        if (!toBase(idle[c])) break;
        for (int i : all) idle[c][i] -= P0[i];
    }

    // Pass 1: hold every key from the rest state until the mechanism has clearly moved (or it stalls / times out)
    // and keep the base-frame positions at that moment.
    struct Sample { MechanismProbeDir* out; int chunks; std::vector<Vector3> pos; };
    std::vector<Sample> samples;
    std::vector<Vector3> B(nn), D(nn);
    const std::vector<Vector3>& A = P0;
    auto hold = [&](int key, MechanismProbeDir& out) {
        out.tested = true;
        restore();
        a.SetCommandInput(key, 1.0f);
        int c = 0;
        bool ok = false;
        while (c < maxChunks && !broken)
        {
            step(chunk);
            ++c;
            if (c < 2 && c < maxChunks) continue;
            if (!toBase(B)) { ok = false; break; }
            float maxD = 0.0f;
            for (int i : all) maxD = std::max(maxD, (B[i] - A[i] - idle[c][i]).length());
            ok = std::isfinite(maxD);
            if (!ok || maxD >= opt.targetDisplacement) break;
            // Blocked at a stop: nothing has started moving after the stall time
            if (c * chunk * dt >= opt.stallSeconds && maxD < 0.25f * opt.minDisplacement) break;
        }
        a.SetCommandInput(key, 0.0f);
        if (ok && !broken) samples.push_back({&out, c, B});
    };
    for (size_t pi = 0; pi < a.ar_command_pairs.size() && !broken; ++pi)
    {
        const auto& cp = a.ar_command_pairs[pi];
        if (cp.is1Press) continue;
        if (!opt.pairMask.empty() && (pi >= opt.pairMask.size() || !opt.pairMask[pi])) continue;
        auto& pr = res.pairs[pi];
        if (keyUsable(cp.shortKey)) hold(cp.shortKey, pr.s);
        if (cp.longKey != cp.shortKey && keyUsable(cp.longKey)) hold(cp.longKey, pr.l);
    }

    // Pass 3: metrics
    for (auto& sm : samples)
    {
        if (broken) break;
        const int c = sm.chunks;
        for (int i : all) D[i] = sm.pos[i] - A[i] - idle[c][i];
        MeasureDir(F, A, D, c * chunk * dt, opt.minDisplacement, *sm.out);
    }
    for (auto& pr : res.pairs)
        if (pr.longKey == pr.shortKey) pr.l = pr.s;
    if (broken)
    {
        // Unstable copy: discard everything rather than report garbage
        for (auto& pr : res.pairs) { pr.s = MechanismProbeDir(); pr.l = MechanismProbeDir(); }
        res.ok = false;
    }
    return finish();
}

MechanismProbeResult ProbeMechanismsFromText(const std::string& truckText, const std::string& filename,
                                             const std::string& sectionConfig, const std::string& torqueModels,
                                             const std::string& inertiaModels, const MechanismProbeOptions& opt)
{
    const auto t0 = std::chrono::steady_clock::now();
    auto load = [&](Actor& act) {
        return act.LoadFromTruckText(truckText, filename, Vector3::ZERO, Quaternion::IDENTITY, torqueModels, inertiaModels, sectionConfig);
    };
    auto first = std::make_unique<Actor>();
    MechanismProbeResult res;
    if (!load(*first)) return res;

    // Split the probe-able pairs over a few independent off-world copies (each actuation restarts from the
    // rest state anyway, so the copies give the same result as a single sequential run).
    std::vector<size_t> todo;
    for (size_t pi = 0; pi < first->ar_command_pairs.size(); ++pi)
        if (!first->ar_command_pairs[pi].is1Press && (opt.pairMask.empty() || (pi < opt.pairMask.size() && opt.pairMask[pi])))
            todo.push_back(pi);
    const unsigned hw = std::max(1u, std::thread::hardware_concurrency());
    const int nThreads = static_cast<int>(std::max<size_t>(1, std::min<size_t>({todo.size(), static_cast<size_t>(std::max(1, opt.maxThreads)), static_cast<size_t>(hw)})));
    if (nThreads <= 1)
    {
        res = ProbeMechanisms(*first, opt);
    }
    else
    {
        std::vector<MechanismProbeResult> part(nThreads);
        std::vector<std::thread> threads;
        for (int t = 0; t < nThreads; ++t)
        {
            threads.emplace_back([&, t]() {
                MechanismProbeOptions o = opt;
                o.pairMask.assign(first->ar_command_pairs.size(), 0);
                for (size_t k = t; k < todo.size(); k += nThreads) o.pairMask[todo[k]] = 1;
                if (t == 0)
                {
                    part[t] = ProbeMechanisms(*first, o);
                    return;
                }
                Actor copy;
                if (load(copy)) part[t] = ProbeMechanisms(copy, o);
            });
        }
        for (auto& th : threads) th.join();
        res = part[0];
        for (int t = 1; t < nThreads; ++t)
        {
            res.ok = res.ok && part[t].ok && part[t].pairs.size() == res.pairs.size();
            res.steps += part[t].steps;
            if (part[t].pairs.size() != res.pairs.size()) continue;
            for (size_t k = t; k < todo.size(); k += nThreads) res.pairs[todo[k]] = part[t].pairs[todo[k]];
        }
        if (!res.ok)
            for (auto& pr : res.pairs) { pr.s = MechanismProbeDir(); pr.l = MechanismProbeDir(); }
    }
    res.ms = std::chrono::duration<float, std::milli>(std::chrono::steady_clock::now() - t0).count();
    return res;
}

MechanismProbeDir MeasureActorMotion(const Actor& a, const std::vector<Vector3>& before, const std::vector<Vector3>& after, float seconds,
                                     const std::vector<int>& focus)
{
    MechanismProbeDir out;
    out.tested = true;
    const int nn = a.ar_num_nodes;
    if (nn < 3 || static_cast<int>(before.size()) != nn || static_cast<int>(after.size()) != nn) return out;
    for (int i = 0; i < nn; ++i)
        if (!Finite(before[i]) || !Finite(after[i])) return out;
    Vector3 up = a.GetUp();
    Vector3 fwd = a.GetDirection();
    fwd -= up * fwd.dotProduct(up);
    if (fwd.squaredLength() < 1e-6f || up.squaredLength() < 1e-6f) return out;
    up.normalise();
    fwd.normalise();
    ProbeFrame F = MakeFrame(a, before, up, fwd);
    const RigidFit fb = FitBase(before, after, F.base);
    if (!fb.valid) return out;
    std::vector<Vector3> D(nn, Vector3::ZERO);
    for (int i : F.all) D[i] = fb.Inverse(after[i]) - before[i];
    if (!focus.empty())
    {
        std::vector<int> sel;
        for (int i : focus)
            if (i >= 0 && i < nn) sel.push_back(i);
        if (!sel.empty()) F.all.swap(sel);
    }
    MeasureDir(F, before, D, seconds, 0.004f, out);
    return out;
}

const MechanismProbeResult& Actor::GetMechanismProbe() const
{
    if (!m_mech_probe)
    {
        auto r = std::make_shared<MechanismProbeResult>();
        if (m_src_text)
        {
            bool needed = false;
            for (const auto& cp : ar_command_pairs)
                if (!cp.is1Press) needed = true;
            if (needed)
                *r = ProbeMechanismsFromText(*m_src_text, m_src_filename, m_src_section_config, m_src_torque_models, m_src_inertia_models);
            else
            {
                r->ok = true;
                r->pairs.resize(ar_command_pairs.size());
            }
            // Same text and config give the same pair list; guard against a mismatch anyway
            if (r->pairs.size() != ar_command_pairs.size())
            {
                r->ok = false;
                r->pairs.assign(ar_command_pairs.size(), MechanismProbePair());
            }
        }
        m_mech_probe = r;
    }
    return *m_mech_probe;
}

} // namespace RoR
