/*
    Rixof "Level C" mod fleet test.

    Loads every RoR actor file (.truck/.trailer/.load/.car/.machine/.boat) found under a local test-mods
    directory and exercises it on flat terrain:
      * spawn + settle 3 s   : no NaN, no explosion, resting height, not sinking, broken beams
      * drive (engine only)  : 5 s full throttle, then brake
      * commands / rotators  : actuate every key 3 s, measure commanded vs. real beam/rotator movement
      * sectionconfig        : each config is tested separately (text-level filter with upstream semantics)
      * LITE physics         : drive test again with RoRWorld::SetPhysicsDetail(1)
      * scenarios            : tractor+trailer coupling, crane ties, spreader hooks, tow-truck hooks,
                               car-carrier ties, excavator/loader attachments, winch ties

    The content is NOT part of the repository (third-party mods, local testing only). The test is only active
    when RIXOF_TEST_MODS_DIR is set or the default directory (ROR_DEFAULT_TEST_MODS_DIR) exists; otherwise it
    prints SKIP and passes.

    It hard-fails only on crashes, NaN positions, explosions and fall-through. Functional problems (commands that
    do not move, failed couplings, weak drive) are printed as warnings and written to the report
    (<mods dir>/fleet-report.md + fleet-report.json, override with RIXOF_FLEET_REPORT=<path-without-ext>).

    Environment:
      RIXOF_TEST_MODS_DIR     mods root (default: ROR_DEFAULT_TEST_MODS_DIR)
      RIXOF_TEST_MODS_EXTRA   extra ':'-separated dirs to scan (default: ROR_DEFAULT_TEST_MODS_EXTRA)
      RIXOF_FLEET_FILTER      only run jobs whose name contains this substring (case-insensitive)
      RIXOF_FLEET_JOBS        parallel worker processes (default 3)
      RIXOF_FLEET_TIMEOUT     per-job timeout seconds (default 900)
      RIXOF_FLEET_NO_SCENARIOS / RIXOF_FLEET_NO_VEHICLES  skip one of the two job groups
*/

#include "RoRActor.h"
#include "RoRWorld.h"

#include <algorithm>
#include <cctype>
#include <chrono>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <filesystem>
#include <fstream>
#include <functional>
#include <iomanip>
#include <iostream>
#include <map>
#include <set>
#include <sstream>
#include <string>
#include <type_traits>
#include <utility>
#include <vector>

#if defined(__linux__) || defined(__APPLE__)
#include <csignal>
#include <sys/wait.h>
#include <unistd.h>
#define FLEET_HAVE_FORK 1
#else
#define FLEET_HAVE_FORK 0
#endif

#ifndef ROR_DEFAULT_TEST_MODS_DIR
#define ROR_DEFAULT_TEST_MODS_DIR "/home/komari/projects/rixof/test-mods"
#endif
#ifndef ROR_DEFAULT_TEST_MODS_EXTRA
#define ROR_DEFAULT_TEST_MODS_EXTRA ""
#endif

using namespace Ogre;
using namespace RoR;
namespace fs = std::filesystem;

namespace {

// ------------------------------------------------------------------------------------------------
// Small utilities
// ------------------------------------------------------------------------------------------------

std::string g_gmCfg, g_tqCfg, g_inCfg;

int Steps(float seconds) { return static_cast<int>(std::lround(seconds / PHYSICS_DT)); }

std::string ReadFile(const std::string& path)
{
    std::ifstream ifs(path, std::ios::binary);
    if (!ifs.is_open()) return {};
    std::ostringstream oss;
    oss << ifs.rdbuf();
    return oss.str();
}

std::string Lower(std::string s)
{
    for (char& c : s) c = static_cast<char>(std::tolower(static_cast<unsigned char>(c)));
    return s;
}

std::string Fmt(float v, int prec = 2)
{
    if (!std::isfinite(v)) return "nan";
    std::ostringstream o;
    o << std::fixed << std::setprecision(prec) << v;
    return o.str();
}

std::string JsonEsc(const std::string& s)
{
    std::string o;
    for (char c : s)
    {
        switch (c)
        {
        case '"': o += "\\\""; break;
        case '\\': o += "\\\\"; break;
        case '\n': o += "\\n"; break;
        case '\t': o += "\\t"; break;
        default:
            if (static_cast<unsigned char>(c) < 0x20) { char b[8]; std::snprintf(b, sizeof b, "\\u%04x", c); o += b; }
            else o += c;
        }
    }
    return o;
}

std::string MdEsc(std::string s)
{
    for (char& c : s) if (c == '|' || c == '\n') c = '/';
    return s;
}

std::string JStr(const std::string& s) { return "\"" + JsonEsc(s) + "\""; }
std::string JNum(float v) { return std::isfinite(v) ? Fmt(v, 3) : "null"; }

std::vector<std::string> Tokens(const std::string& line)
{
    std::vector<std::string> out;
    std::string cur;
    for (char c : line)
    {
        if (c == ' ' || c == '\t' || c == ',' || c == '\r')
        {
            if (!cur.empty()) { out.push_back(cur); cur.clear(); }
        }
        else cur += c;
    }
    if (!cur.empty()) out.push_back(cur);
    return out;
}

// ------------------------------------------------------------------------------------------------
// sectionconfig handling (upstream semantics: root module + the selected module)
// ------------------------------------------------------------------------------------------------

std::vector<std::string> FindSectionConfigs(const std::string& text)
{
    std::vector<std::string> cfgs;
    std::istringstream is(text);
    std::string line;
    while (std::getline(is, line))
    {
        auto t = Tokens(line);
        if (t.size() >= 3 && Lower(t[0]) == "sectionconfig")
            if (std::find(cfgs.begin(), cfgs.end(), t[2]) == cfgs.end())
                cfgs.push_back(t[2]);
    }
    return cfgs;
}

// Keep root content and the content of `section <ver> <names...>` blocks that list `cfg`.
std::string FilterForSectionConfig(const std::string& text, const std::string& cfg)
{
    std::ostringstream out;
    std::istringstream is(text);
    std::string line;
    bool inSection = false;
    bool keep = true;
    while (std::getline(is, line))
    {
        auto t = Tokens(line);
        const std::string kw = t.empty() ? std::string() : Lower(t[0]);
        if (kw == "sectionconfig") continue;
        if (kw == "section")
        {
            inSection = true;
            keep = false;
            for (size_t i = 2; i < t.size(); ++i)
                if (t[i] == cfg) keep = true;
            continue;
        }
        if (kw == "end_section")
        {
            inSection = false;
            keep = true;
            continue;
        }
        if (!inSection || keep)
            out << line << "\n";
    }
    return out.str();
}

// ------------------------------------------------------------------------------------------------
// World / actor helpers
// ------------------------------------------------------------------------------------------------

// Agent-independent detection of the loader's section-config API (RoRWorld::SetPendingSectionConfig).
template <typename W, typename = void> struct HasPendingSectionConfig : std::false_type {};
template <typename W>
struct HasPendingSectionConfig<W, std::void_t<decltype(std::declval<W&>().SetPendingSectionConfig(std::string()))>> : std::true_type {};
template <typename A, typename = void> struct HasActorSectionConfig : std::false_type {};
template <typename A>
struct HasActorSectionConfig<A, std::void_t<decltype(std::declval<A&>().ar_section_config)>> : std::true_type {};

// Loads `rawText` with section config `cfg` ("" = loader default, "(raw)" = loader default too).
// Uses the loader API when available; otherwise filters the text with upstream semantics.
// `how` receives a short description of the mechanism used; `active` the config the loader reports.
template <typename W>
bool LoadWithConfig(W& w, const std::string& rawText, const std::string& path, const std::string& cfg, std::string& how, std::string& active)
{
    const bool wantCfg = !cfg.empty() && cfg != "(raw)";
    bool ok = false;
    if constexpr (HasPendingSectionConfig<W>::value)
    {
        if (wantCfg) w.SetPendingSectionConfig(cfg);
        ok = w.LoadVehicleFromText(rawText, path);
        how = wantCfg ? "loader API" : "loader default";
    }
    else
    {
        ok = w.LoadVehicleFromText(wantCfg ? FilterForSectionConfig(rawText, cfg) : rawText, path);
        how = wantCfg ? "test text filter (no loader API)" : "loader ignores sections (all merged)";
    }
    active.clear();
    if constexpr (HasActorSectionConfig<Actor>::value)
    {
        if (ok && w.GetActor()) active = w.GetActor()->ar_section_config;
    }
    return ok;
}

constexpr float kWorld = 2048.0f;
const Vector3 kStart(1024.0f, 0.0f, 1024.0f);

bool InitFlatWorld(RoRWorld& w)
{
    if (!w.Initialize(g_gmCfg, g_tqCfg, g_inCfg)) return false;
    std::vector<float> h(4, 0.0f);
    return w.LoadCustomTerrain(kWorld, 1.0f, kWorld, kStart, DEFAULT_GRAVITY, 2, 2, h);
}

struct Snap
{
    bool finite = true;
    int nanNodes = 0;
    Vector3 mn{0, 0, 0}, mx{0, 0, 0}, avg{0, 0, 0};
    float radius = 0.0f;   // max node distance from avg
    float maxSpeed = 0.0f;
    float minY = 0.0f;      // lowest node that has ground contact (nd_no_ground_contact nodes may legally sink)
    float minYAll = 0.0f;   // lowest node of all
    int broken = 0;
    int contacts = 0;
    int numNodes = 0;
};

Snap TakeSnap(const Actor* a)
{
    Snap s;
    if (!a || !a->ar_nodes || a->ar_num_nodes <= 0) { s.finite = false; return s; }
    s.numNodes = a->ar_num_nodes;
    s.mn = Vector3(1e30f, 1e30f, 1e30f);
    s.mx = Vector3(-1e30f, -1e30f, -1e30f);
    Vector3 sum(0, 0, 0);
    int n = 0;
    s.minY = 1e30f;
    for (int i = 0; i < a->ar_num_nodes; ++i)
    {
        const Vector3& p = a->ar_nodes[i].AbsPosition;
        const Vector3& v = a->ar_nodes[i].Velocity;
        if (!std::isfinite(p.x) || !std::isfinite(p.y) || !std::isfinite(p.z) ||
            !std::isfinite(v.x) || !std::isfinite(v.y) || !std::isfinite(v.z))
        {
            s.finite = false;
            s.nanNodes++;
            continue;
        }
        s.mn.makeFloor(p);
        s.mx.makeCeil(p);
        if (!a->ar_nodes[i].nd_no_ground_contact) s.minY = std::min(s.minY, p.y);
        sum += p;
        n++;
        s.maxSpeed = std::max(s.maxSpeed, v.length());
    }
    if (n > 0) s.avg = sum / static_cast<float>(n);
    for (int i = 0; i < a->ar_num_nodes; ++i)
    {
        const Vector3& p = a->ar_nodes[i].AbsPosition;
        if (std::isfinite(p.x) && std::isfinite(p.y) && std::isfinite(p.z))
            s.radius = std::max(s.radius, p.distance(s.avg));
    }
    s.minYAll = s.mn.y;
    if (s.minY > 1e29f) s.minY = s.mn.y;
    s.broken = a->GetBrokenBeamCount();
    s.contacts = a->GetActiveGroundContacts();
    return s;
}

// Robust explosion detector: fraction of nodes that left a generous sphere around the reference shape.
float FlyAwayFraction(const Actor* a, float refRadius)
{
    if (!a || a->ar_num_nodes <= 0) return 0.0f;
    Snap s = TakeSnap(a);
    const float lim = refRadius * 2.5f + 10.0f;
    int out = 0;
    for (int i = 0; i < a->ar_num_nodes; ++i)
    {
        const Vector3& p = a->ar_nodes[i].AbsPosition;
        if (!std::isfinite(p.x) || !std::isfinite(p.y) || !std::isfinite(p.z) || p.distance(s.avg) > lim) out++;
    }
    return static_cast<float>(out) / static_cast<float>(a->ar_num_nodes);
}

std::string Category(const std::string& relPath)
{
    const std::string p = Lower(relPath);
    struct Rule { const char* re; const char* cat; };
    static const std::vector<std::pair<std::vector<std::string>, std::string>> rules = {
        {{"winch"}, "winches"},
        {{"terex", "crane", "liebherr"}, "cranes"},
        {{"wrecker", "t800"}, "tow trucks"},
        {{"rollback", "flatdeck", "carrier", "ramp"}, "car carriers"},
        {{"komatsu-pc", "450lc", "excavat"}, "excavators"},
        {{"zetor", "k700", "kirovets", "mf4wd", "harrow", "seeder", "spinner"}, "tractors"},
        {{"dump", "tipper", "woodchip"}, "dump trucks"},
        {{"hl940", "loader", "reachstacker", "forklift", "8fd"}, "loaders"},
        {{"dafsemi", "semi", "neg-boom", "lowboy"}, "tractor+semitrailers"},
        {{"container"}, "containers/loads"},
        {{"gd655", "grader"}, "graders"},
    };
    for (const auto& r : rules)
        for (const auto& k : r.first)
            if (p.find(k) != std::string::npos) return r.second;
    return "cars";
}

// ------------------------------------------------------------------------------------------------
// Result model
// ------------------------------------------------------------------------------------------------

struct CmdDirResult
{
    int key = 0;
    float cmdDelta = 0.0f;  // max |beam.L change| (commanded length, m)
    float actDelta = 0.0f;  // max |node distance change| (real, m)
    float rotCmdDeg = 0.0f; // commanded rotator angle change
    float rotActDeg = 0.0f; // real rotation around the rotator axis
    int brokenDelta = 0;
    bool fatal = false;
};

struct CmdPairResult
{
    std::string label;
    int shortKey = 0, longKey = 0;
    bool isRotator = false;
    bool is1Press = false;
    int numBeams = 0;
    int numRotators = 0;
    CmdDirResult dirs[2];
    std::string verdict;
};

struct JobResult
{
    std::string name;      // display name
    std::string file;      // relative path or scenario name
    std::string config;    // section config or ""
    std::string category;
    std::string kind = "vehicle"; // vehicle | scenario
    bool loaded = false;
    int nodes = 0, beams = 0, wheels = 0, shocks = 0, hydros = 0, rotators = 0, commandPairs = 0;
    int hooks = 0, ties = 0, ropes = 0, ropables = 0, couplers = 0, slidenodes = 0;
    float mass = 0.0f;
    bool hasEngine = false;
    std::string actorType;

    // settle
    float restHeight = NAN;    // avg node y above ground after settle
    float spawnHeight = NAN;   // avg node y above ground at spawn
    float minNodeY = NAN;      // lowest node relative to ground
    float settleRadius = NAN;  // max node distance from centre
    float spawnRadius = NAN;
    int brokenSettle = -1;
    int contactsSettle = -1;
    float upY = NAN;
    float settleMaxSpeed = NAN;

    // drive
    bool driveTested = false;
    float driveSpeedKmh = NAN;
    float driveDist = NAN;
    int driveGear = 0;
    float driveRpm = NAN;
    float brakeSpeedKmh = NAN;
    int brokenDrive = -1;

    // lite
    bool liteTested = false;
    bool liteActive = false;
    float liteSpeedKmh = NAN;
    float liteDist = NAN;

    std::vector<CmdPairResult> cmds;
    int cmdOk = 0, cmdStuck = 0, cmdNoop = 0, cmdBreak = 0;
    int brokenAfterCmds = -1;

    // scenario
    std::string scenarioMode;
    std::string scenarioOutcome;
    std::map<std::string, std::string> scenarioMetrics;

    std::vector<std::string> warnings;
    std::vector<std::string> fatals;
    double wallSeconds = 0.0;

    void Warn(const std::string& w) { warnings.push_back(w); }
    void Fatal(const std::string& f) { fatals.push_back(f); }
};

// ------------------------------------------------------------------------------------------------
// Fatal guards
// ------------------------------------------------------------------------------------------------

struct Guard
{
    JobResult& r;
    float refRadius = 5.0f;
    bool tripped = false;

    // returns false if the actor is in a fatal state (and records it once)
    bool Check(const Actor* a, const std::string& phase)
    {
        if (tripped) return false;
        Snap s = TakeSnap(a);
        if (!s.finite)
        {
            r.Fatal(phase + ": NaN/Inf node positions (" + std::to_string(s.nanNodes) + " nodes)");
            tripped = true;
            return false;
        }
        const float fly = FlyAwayFraction(a, refRadius);
        if (fly > 0.10f)
        {
            r.Fatal(phase + ": EXPLOSION - " + Fmt(fly * 100.0f, 0) + "% of nodes flew > " + Fmt(refRadius * 2.5f + 10.0f, 0) + " m from centre");
            tripped = true;
            return false;
        }
        if (s.avg.y < -2.0f && s.contacts == 0)
        {
            r.Fatal(phase + ": fell through the ground (avg y=" + Fmt(s.avg.y) + ")");
            tripped = true;
            return false;
        }
        if (s.maxSpeed > 400.0f)
        {
            r.Fatal(phase + ": node speed " + Fmt(s.maxSpeed, 0) + " m/s (numeric blow-up)");
            tripped = true;
            return false;
        }
        return true;
    }
};

// Step in "frames" of 100 substeps (50 ms) and check health every frame.
bool StepChecked(RoRWorld& w, int steps, Guard& g, const std::string& phase, const std::vector<int>& actorIdx = {},
                 const std::function<void()>& perFrame = nullptr)
{
    const int frame = 100;
    int done = 0;
    while (done < steps)
    {
        const int n = std::min(frame, steps - done);
        w.StepExactSubsteps(n);
        done += n;
        if (perFrame) perFrame();
        if (actorIdx.empty())
        {
            if (!g.Check(w.GetActor(), phase)) return false;
        }
        else
        {
            for (int i : actorIdx)
                if (!g.Check(w.GetActorAt(i), phase + "[actor " + std::to_string(i) + "]")) return false;
        }
    }
    return true;
}

// ------------------------------------------------------------------------------------------------
// Command measurement
// ------------------------------------------------------------------------------------------------

float BeamRealLen(const Actor* a, int bi)
{
    const beam_t& b = a->ar_beams[bi];
    if (!b.p1 || !b.p2) return 0.0f;
    return b.p1->AbsPosition.distance(b.p2->AbsPosition);
}

float RotatorRealAngle(const Actor* a, int ri)
{
    const rotator_t& r = a->ar_rotators[ri];
    const auto P = [&](NodeNum_t n) { return a->ar_nodes[n].AbsPosition; };
    Vector3 axis = P(r.axis2) - P(r.axis1);
    if (axis.squaredLength() < 1e-8f) return 0.0f;
    axis.normalise();
    Vector3 v1 = P(r.nodes1[0]) - P(r.axis1);
    Vector3 v2 = P(r.nodes2[0]) - P(r.axis1);
    v1 -= axis * v1.dotProduct(axis);
    v2 -= axis * v2.dotProduct(axis);
    return std::atan2(v1.crossProduct(v2).dotProduct(axis), v1.dotProduct(v2));
}

float WrapPi(float a)
{
    while (a > Math::PI) a -= 2.0f * Math::PI;
    while (a < -Math::PI) a += 2.0f * Math::PI;
    return a;
}

std::set<int> KeyBeams(Actor* a, int key)
{
    std::set<int> s;
    if (key < 1 || key > MAX_COMMANDS) return s;
    for (const auto& cb : a->ar_command_key[key].beams)
        if (cb.cmb_beam_index < a->ar_num_beams) s.insert(cb.cmb_beam_index);
    return s;
}

std::set<int> KeyRotators(Actor* a, int key)
{
    std::set<int> s;
    if (key < 1 || key > MAX_COMMANDS) return s;
    for (int r : a->ar_command_key[key].rotators)
    {
        const int ri = std::abs(r) - 1;
        if (ri >= 0 && ri < a->ar_num_rotators) s.insert(ri);
    }
    return s;
}

CmdDirResult ActuateKey(RoRWorld& w, Actor* a, int key, const std::set<int>& beams, const std::set<int>& rots,
                        float seconds, Guard& g, const std::string& phase)
{
    CmdDirResult d;
    d.key = key;
    std::map<int, float> cmdL0, actL0;
    for (int bi : beams) { cmdL0[bi] = a->ar_beams[bi].L; actL0[bi] = BeamRealLen(a, bi); }
    std::map<int, float> rotCmd0, rotAccum, rotPrev;
    for (int ri : rots) { rotCmd0[ri] = a->ar_rotators[ri].angle; rotPrev[ri] = RotatorRealAngle(a, ri); rotAccum[ri] = 0.0f; }
    const int broken0 = a->GetBrokenBeamCount();

    auto sampleRot = [&]() {
        for (int ri : rots)
        {
            const float cur = RotatorRealAngle(a, ri);
            rotAccum[ri] += WrapPi(cur - rotPrev[ri]);
            rotPrev[ri] = cur;
        }
    };

    a->SetCommandInput(key, 1.0f);
    bool ok = StepChecked(w, Steps(seconds), g, phase, {}, sampleRot);
    a->SetCommandInput(key, 0.0f);
    if (ok) ok = StepChecked(w, Steps(0.25f), g, phase, {}, sampleRot);
    d.fatal = !ok;
    if (!ok) return d;

    for (int bi : beams)
    {
        d.cmdDelta = std::max(d.cmdDelta, std::fabs(a->ar_beams[bi].L - cmdL0[bi]));
        d.actDelta = std::max(d.actDelta, std::fabs(BeamRealLen(a, bi) - actL0[bi]));
    }
    for (int ri : rots)
    {
        d.rotCmdDeg = std::max(d.rotCmdDeg, std::fabs(a->ar_rotators[ri].angle - rotCmd0[ri]) * 57.2958f);
        d.rotActDeg = std::max(d.rotActDeg, std::fabs(rotAccum[ri]) * 57.2958f);
    }
    d.brokenDelta = a->GetBrokenBeamCount() - broken0;
    return d;
}

// ------------------------------------------------------------------------------------------------
// Vehicle job
// ------------------------------------------------------------------------------------------------

void FillStatic(JobResult& r, const Actor* a)
{
    r.loaded = true;
    r.nodes = a->ar_num_nodes;
    r.beams = a->ar_num_beams;
    r.wheels = a->ar_num_wheels;
    r.shocks = a->ar_num_shocks;
    r.hydros = static_cast<int>(a->ar_hydros.size());
    r.rotators = a->ar_num_rotators;
    r.commandPairs = static_cast<int>(a->ar_command_pairs.size());
    r.hooks = static_cast<int>(a->ar_hooks.size());
    r.ties = static_cast<int>(a->ar_ties.size());
    r.ropes = static_cast<int>(a->ar_ropes.size());
    r.ropables = static_cast<int>(a->ar_ropables.size());
    r.couplers = static_cast<int>(a->ar_couplers.size());
    r.slidenodes = static_cast<int>(a->ar_slidenodes.size());
    r.mass = a->ar_total_mass;
    r.hasEngine = a->HasEngine();
    r.actorType = a->ar_driveable == NOT_DRIVEABLE ? "load" : (a->ar_driveable == MACHINE ? "machine" : "truck");
}

void RunCommands(RoRWorld& w, Actor* a, JobResult& r, Guard& g)
{
    if (a->HasEngine())
    {
        a->SetEngineRunning(true);
        a->SetParkingBrake(true);
        a->SetThrottle(0.0f);
    }

    std::set<int> covered;
    struct Pair { int s, l; std::string label; bool rot, onePress; };
    std::vector<Pair> pairs;
    for (const auto& cp : a->ar_command_pairs)
    {
        pairs.push_back({cp.shortKey, cp.longKey, cp.description, cp.isRotator, cp.is1Press});
        covered.insert(cp.shortKey);
        covered.insert(cp.longKey);
    }
    // keys that have beams/rotators but are not part of a listed pair
    for (int k = 1; k <= MAX_COMMANDS; ++k)
    {
        if (covered.count(k)) continue;
        if (a->ar_command_key[k].beams.empty() && a->ar_command_key[k].rotators.empty()) continue;
        pairs.push_back({k, k, "(unpaired key " + std::to_string(k) + ")", !a->ar_command_key[k].rotators.empty(), false});
    }

    for (const auto& p : pairs)
    {
        if (g.tripped) break;
        CmdPairResult cr;
        cr.label = p.label.empty() ? ("cmd " + std::to_string(p.s) + "/" + std::to_string(p.l)) : p.label;
        cr.shortKey = p.s;
        cr.longKey = p.l;
        cr.isRotator = p.rot;
        cr.is1Press = p.onePress;
        std::set<int> beams = KeyBeams(a, p.s);
        for (int b : KeyBeams(a, p.l)) beams.insert(b);
        std::set<int> rots = KeyRotators(a, p.s);
        for (int ro : KeyRotators(a, p.l)) rots.insert(ro);
        cr.numBeams = static_cast<int>(beams.size());
        cr.numRotators = static_cast<int>(rots.size());
        const int keys[2] = {p.s, p.l};
        const int nDirs = (p.s == p.l) ? 1 : 2;
        for (int di = 0; di < nDirs; ++di)
        {
            cr.dirs[di] = ActuateKey(w, a, keys[di], beams, rots, 3.0f, g,
                                     "command '" + cr.label + "' key " + std::to_string(keys[di]));
            if (cr.dirs[di].fatal) break;
        }
        float maxCmd = 0, maxAct = 0, maxRotCmd = 0, maxRotAct = 0;
        int brk = 0;
        bool fatal = false;
        for (int di = 0; di < nDirs; ++di)
        {
            maxCmd = std::max(maxCmd, cr.dirs[di].cmdDelta);
            maxAct = std::max(maxAct, cr.dirs[di].actDelta);
            maxRotCmd = std::max(maxRotCmd, cr.dirs[di].rotCmdDeg);
            maxRotAct = std::max(maxRotAct, cr.dirs[di].rotActDeg);
            brk += cr.dirs[di].brokenDelta;
            fatal = fatal || cr.dirs[di].fatal;
        }
        if (fatal) { cr.verdict = "EXPLODE"; }
        else if (maxAct > 0.02f || maxRotAct > 2.0f)
        {
            cr.verdict = (brk > 2) ? "MOVES+BREAKS" : "OK";
            if (brk > 2) r.cmdBreak++; else r.cmdOk++;
        }
        else if (maxCmd > 0.02f || maxRotCmd > 2.0f) { cr.verdict = "STUCK"; r.cmdStuck++; }
        else { cr.verdict = "NO-MOVE"; r.cmdNoop++; }
        if (cr.verdict != "OK")
            r.Warn("command '" + cr.label + "' (" + std::to_string(p.s) + "/" + std::to_string(p.l) + ") " + cr.verdict +
                   ": cmdΔ=" + Fmt(maxCmd, 3) + "m realΔ=" + Fmt(maxAct, 3) + "m rotCmd=" + Fmt(maxRotCmd, 1) +
                   "° rotReal=" + Fmt(maxRotAct, 1) + "° broken+" + std::to_string(brk));
        // P1 regression guard: with the engine running every rotator key must at least advance the commanded angle
        // (upstream CalcCommands primes the hydraulic pump per requested key; rotators default to needs_engine=false)
        if (cr.numRotators > 0 && maxRotCmd < 0.5f && !fatal)
            r.Fatal("regression: rotator command '" + cr.label + "' (" + std::to_string(p.s) + "/" + std::to_string(p.l) +
                    ") never advanced its commanded angle (rotCmd=" + Fmt(maxRotCmd, 1) + "°)");
        r.cmds.push_back(cr);
    }
    r.brokenAfterCmds = a->GetBrokenBeamCount();
}

void RunVehicleJob(const std::string& path, const std::string& rel, const std::string& cfg, JobResult& r)
{
    r.file = rel;
    r.config = cfg;
    r.category = Category(rel);
    r.name = fs::path(rel).filename().string() + (cfg.empty() ? "" : " [" + cfg + "]");
    const std::string text = ReadFile(path);
    if (text.empty()) { r.Warn("cannot read file"); return; }
    std::string how, active;
    auto load = [&](RoRWorld& world) { return LoadWithConfig(world, text, path, cfg, how, active); };

    RoRWorld w;
    if (!InitFlatWorld(w)) { r.Fatal("world init failed"); return; }
    if (!load(w))
    {
        r.Warn("LoadVehicleFromText() returned false (loader rejected the file)");
        return;
    }
    Actor* a = w.GetActor();
    FillStatic(r, a);
    if (!cfg.empty())
    {
        r.scenarioMetrics["config_mechanism"] = how;
        r.scenarioMetrics["config_active"] = active;
        if (cfg != "(raw)" && how == "loader API" && active != cfg)
            r.Warn("section config '" + cfg + "' requested but loader reports active config '" + active + "'");
    }
    const float ground = 0.0f;
    Snap s0 = TakeSnap(a);
    r.spawnHeight = s0.avg.y - ground;
    r.spawnRadius = s0.radius;
    Guard g{r, std::max(1.0f, s0.radius)};
    if (!g.Check(a, "spawn")) return;

    // ---- settle 3 s
    if (a->HasEngine()) a->SetParkingBrake(true);
    if (!StepChecked(w, Steps(3.0f), g, "settle")) return;
    Snap s1 = TakeSnap(a);
    r.restHeight = s1.avg.y - ground;
    r.minNodeY = s1.minY - ground;
    r.settleRadius = s1.radius;
    r.brokenSettle = s1.broken;
    r.contactsSettle = s1.contacts;
    r.upY = a->GetUp().y;
    r.settleMaxSpeed = s1.maxSpeed;
    if (s1.minY < ground - 0.25f) r.Warn("ground-contact node(s) " + Fmt(ground - s1.minY) + " m below ground after settle (sinking)");
    // P3 regression (hard): spawn places the lowest ground-contact node just above the ground (upstream
    // getMinHeight(skip_virtual_nodes)); no-ground-contact nodes (tow booms, chains) may hang below it.
    if (s0.minY - ground > 0.3f)
        r.Fatal("spawned " + Fmt(s0.minY - ground) + " m above the ground: spawn placement must ignore no-ground-contact/cinecam nodes");
    if (r.restHeight < 0.5f * r.spawnHeight - 0.2f) r.Warn("collapsed: centre height " + Fmt(r.restHeight) + " m vs spawn " + Fmt(r.spawnHeight) + " m");
    if (s1.radius > 1.3f * s0.radius + 0.5f) r.Warn("shape grew after settle: radius " + Fmt(s0.radius) + " -> " + Fmt(s1.radius) + " m");
    if (s1.broken > std::max(2, r.beams / 100)) r.Warn(std::to_string(s1.broken) + " broken beams after 3 s at rest");
    if (s1.maxSpeed > 2.0f) r.Warn("not at rest after 3 s: max node speed " + Fmt(s1.maxSpeed) + " m/s (jitter)");
    if (r.hasEngine && r.wheels > 0 && r.upY < 0.7f) r.Warn("tipped over at rest (up.y=" + Fmt(r.upY) + ")");

    // ---- commands / rotators
    if (!a->ar_command_pairs.empty() || a->ar_num_rotators > 0)
    {
        RunCommands(w, a, r, g);
        if (g.tripped) return;
    }

    // ---- drive (reload so command poses do not influence the result)
    if (a->HasEngine() && r.wheels >= 2)
    {
        if (!load(w)) return;
        a = w.GetActor();
        g.refRadius = std::max(1.0f, TakeSnap(a).radius);
        if (!StepChecked(w, Steps(1.5f), g, "pre-drive settle")) return;
        r.driveTested = true;
        const Vector3 p0 = a->GetPosition();
        const Vector3 fwd = a->GetDirection();
        a->SetEngineRunning(true);
        a->SetParkingBrake(false);
        a->SetReverse(false);
        a->SetBrake(0.0f);
        a->SetThrottle(1.0f);
        if (!StepChecked(w, Steps(5.0f), g, "drive")) return;
        r.driveSpeedKmh = a->GetSpeedKmh();
        r.driveDist = (a->GetPosition() - p0).dotProduct(fwd);
        r.driveGear = a->ar_engine ? a->ar_engine->getGear() : 0;
        r.driveRpm = a->ar_engine ? a->ar_engine->getRPM() : 0.0f;
        a->SetThrottle(0.0f);
        a->SetBrake(1.0f);
        if (!StepChecked(w, Steps(3.0f), g, "brake")) return;
        r.brakeSpeedKmh = a->GetSpeedKmh();
        r.brokenDrive = a->GetBrokenBeamCount();
        if (r.driveSpeedKmh < 3.0f || r.driveDist < 2.0f)
            r.Warn("weak/no drive: " + Fmt(r.driveSpeedKmh, 1) + " km/h, " + Fmt(r.driveDist, 1) + " m forward after 5 s full throttle (gear " +
                   std::to_string(r.driveGear) + ", rpm " + Fmt(r.driveRpm, 0) + ")");
        if (r.brakeSpeedKmh > 5.0f) r.Warn("brakes weak: still " + Fmt(r.brakeSpeedKmh, 1) + " km/h after 3 s full brake");
        if (r.brokenDrive > r.brokenSettle + std::max(3, r.beams / 100))
            r.Warn("drive broke " + std::to_string(r.brokenDrive - r.brokenSettle) + " beams");

        // ---- LITE physics
        w.SetPhysicsDetail(1);
        if (load(w))
        {
            a = w.GetActor();
            r.liteTested = true;
            Guard gl{r, std::max(1.0f, TakeSnap(a).radius)};
            if (StepChecked(w, Steps(2.0f), gl, "LITE settle"))
            {
                r.liteActive = a->IsLitePhysicsActive();
                const Vector3 lp0 = a->GetPosition();
                const Vector3 lf = a->GetDirection();
                a->SetEngineRunning(true);
                a->SetParkingBrake(false);
                a->SetReverse(false);
                a->SetBrake(0.0f);
                a->SetThrottle(1.0f);
                if (StepChecked(w, Steps(5.0f), gl, "LITE drive"))
                {
                    r.liteSpeedKmh = a->GetSpeedKmh();
                    r.liteDist = (a->GetPosition() - lp0).dotProduct(lf);
                    if (r.liteSpeedKmh < 3.0f || r.liteDist < 2.0f)
                        r.Warn("LITE: weak/no drive: " + Fmt(r.liteSpeedKmh, 1) + " km/h, " + Fmt(r.liteDist, 1) + " m (lite active=" +
                               (r.liteActive ? "yes" : "no") + ")");
                    else if (std::isfinite(r.driveSpeedKmh) && r.driveSpeedKmh > 5.0f &&
                             (r.liteSpeedKmh > 2.5f * r.driveSpeedKmh || r.liteSpeedKmh < 0.4f * r.driveSpeedKmh))
                        r.Warn("LITE speed " + Fmt(r.liteSpeedKmh, 1) + " km/h deviates strongly from FULL " + Fmt(r.driveSpeedKmh, 1) + " km/h");
                }
            }
        }
        w.SetPhysicsDetail(0);
    }
}

// ------------------------------------------------------------------------------------------------
// Scenarios (two actors)
// ------------------------------------------------------------------------------------------------

enum class Mode { COUPLE, HOOK, TIE_BELOW, TIE_ON_TOP, TIE_BEHIND };

struct Scenario
{
    std::string name;
    std::string category;
    std::string primary;   // relative to a scan root
    std::string secondary;
    Mode mode;
    bool driveAfter = false;
    int hookGroup = 0x7fffffff; // INT_MAX = first hook's group, -1 = keyboard toggle (groups >= -1)
    std::string expect;         // human description
    int raiseKey = 0;           // HOOK: command key that raises the hooks (spreader/boom), 0 = none
    int lowerKey = 0;           // HOOK: command key that lowers the hooks onto the load
    bool hard = false;          // functional failure (not attached / not held / not following) is a hard test failure
    bool expectNoLock = false;  // upstream semantics forbid the attachment (lockgroup mismatch / 9999): attaching is the failure
    std::vector<std::pair<int, float>> rig; // commands run before placement (key, seconds), e.g. crane outriggers/boom
};

std::vector<Scenario> AllScenarios()
{
    return {
        {"DAF semi + box trailer (fifth wheel)", "tractor+semitrailers", "dafsemi/b6b0UID-semi.truck", "dafsemi/b6b0UID-semi.trailer", Mode::COUPLE, true, 0, "kingpin latches into fifth wheel, trailer follows", 0, 0, true},
        {"DAF semi + flatbed trailer (fifth wheel)", "tractor+semitrailers", "dafsemi/b6b0UID-semi.truck", "dafsemi/b6b0UID-semiflat.trailer", Mode::COUPLE, true, 0, "kingpin latches, trailer follows", 0, 0, true},
        {"DAF semi + Neg-Boom 18t lowboy (gooseneck)", "tractor+semitrailers", "dafsemi/b6b0UID-semi.truck", "hub/neg-boom-18-ton-trailer/Neg-Boom-18ton.load", Mode::COUPLE, true, 0, "lowboy gooseneck latches, trailer follows", 0, 0, true},
        {"Terex RT-130 crane ties + 20ft container", "cranes", "hub/terex-rt-130/Terex-RT-130.truck", "hub/20ft-container/20ftcontainer.load", Mode::TIE_BELOW, false, 0,
         "outriggers down, boom up+out, hook lowered to the container, 4 slings tie to its ropables (upstream: min_length 2.0 is a ratio -> slings stay 8 m), hoist lifts it",
         5, 6, true, false, {{13, 6.0f}, {15, 6.0f}, {18, 6.0f}, {4, 60.0f}, {8, 40.0f}}},
        {"Reachstacker spreader hooks + 20ft container", "loaders", "hub/reachstacker-hrs-50/6r49UID_reachstacker.truck", "hub/20ft-container/20ftcontainer.load", Mode::HOOK, false, 0x7fffffff, "spreader twistlocks lock and hold the container", 2, 1, true},
        {"Kenworth T800 wrecker underlift hooks + ETK 2400", "tow trucks", "ror-repo/kenworth-t800-wrecker/T800_Wrecker.truck", "hub/etk-2400/etki2400.truck", Mode::HOOK, true, 0x7fffffff, "underlift hooks lock car, car is towed", 0, 0, true},
        {"Ford wrecker ties + ETK 2400", "tow trucks", "ror-repo/ford-wrecker-ramp/1992fordwrecker.truck", "hub/etk-2400/etki2400.truck", Mode::TIE_BEHIND, true, 0, "tow cables tie to car ropables, car is towed", 0, 0, true},
        {"Ford wrecker ties + winch anchor", "winches", "ror-repo/ford-wrecker-ramp/1992fordwrecker.truck", "ror-repo/winch-anchor/offroad winch anchor.load", Mode::TIE_BEHIND, false, 0, "winch cable ties to anchor and reels it in (content limit: the wrecker tie roots sit 1.56 m high with 1.5 m reach, the ground anchor ropable is out of reach - upstream tieToggle would not tie either)"},
        {"Atego rollback ties + ETK 2400 on bed", "car carriers", "ror-repo/atego-rollback/f719UID-Ategowrecker.truck", "hub/etk-2400/etki2400.truck", Mode::TIE_ON_TOP, true, 0, "car strapped on the bed stays on while driving", 0, 0, true},
        {"Ford flatdeck ties + ETK 2400 on bed", "car carriers", "ror-repo/ford-wrecker-ramp/1992fordflatdeck.truck", "hub/etk-2400/etki2400.truck", Mode::TIE_ON_TOP, true, 0, "car strapped on the bed stays on while driving", 0, 0, true},
        {"Zetor + dump trailer (hitch)", "dump trucks", "ror-repo/zetor-16245/zetor.truck", "ror-repo/dump-trailer/Dump-Trailer.load", Mode::COUPLE, true, 0, "drawbar latches to tractor hitch, trailer follows"},
        {"Kirovets K-700 + dump trailer (hitch)", "tractors", "ror-repo/kirovets-k700/k700.truck", "ror-repo/dump-trailer/Dump-Trailer.load", Mode::COUPLE, true, 0, "drawbar latches, trailer follows"},
        {"Zetor triangle 3-point hooks + harrow", "tractors", "ror-repo/zetor-16245/zetor_triangle.truck", "ror-repo/zetor-16245/Small_harrow.load", Mode::HOOK, true, 0x7fffffff, "3-point hitch hooks lock the implement"},
        {"MF 4WD 3-point hooks + seeder", "tractors", "ror-repo/zetor-16245/mf4wd.truck", "ror-repo/zetor-16245/seeder.load", Mode::HOOK, true, 0x7fffffff, "3-point hitch hooks lock the implement"},
        {"K-700 ties + harrow", "tractors", "ror-repo/kirovets-k700/k700.truck", "ror-repo/zetor-16245/Small_harrow.load", Mode::TIE_BEHIND, true, 0, "ties hold the implement", 0, 0, true},
        {"Komatsu PC450 quick coupler + wide bucket", "excavators", "hub/komatsu-pc450lc8-grapple-poli/Komatsu-PC450LC-8.truck", "hub/komatsu-pc450lc8-grapple-poli/450lc-wide-bucket.load", Mode::HOOK, false, -1, "coupler hooks lock bucket lockgroup nodes"},
        {"Hyundai HL940 coupler + forks", "loaders", "ror-repo/hyundai-hl940-loader/HYUNDAI HL940TM.truck", "ror-repo/hyundai-hl940-loader/HYUNDAI HL940TM FORKS.load", Mode::HOOK, false, -1, "loader coupler hooks lock the forks"},
        {"Hyundai HL940 coupler + bucket", "loaders", "ror-repo/hyundai-hl940-loader/HYUNDAI HL940TM.truck", "ror-repo/hyundai-hl940-loader/HYUNDAI  HL940TM BUCKET.load", Mode::HOOK, false, -1, "loader coupler hooks lock the bucket"},
        {"Toyota 8FD forklift hooks + winch anchor", "loaders", "ror-repo/toyota-8fd-forklift/Toyota-8FD.truck", "ror-repo/winch-anchor/offroad winch anchor.load", Mode::HOOK, false, 0x7fffffff, "fork hooks (lockgroup -8) must NOT lock the anchor (all nodes lockgroup 9999)", 0, 0, true, true},
    };
}

const char* ModeName(Mode m)
{
    switch (m)
    {
    case Mode::COUPLE: return "COUPLE";
    case Mode::HOOK: return "HOOK";
    case Mode::TIE_BELOW: return "TIE_BELOW";
    case Mode::TIE_ON_TOP: return "TIE_ON_TOP";
    case Mode::TIE_BEHIND: return "TIE_BEHIND";
    }
    return "?";
}

Vector3 Centroid(const std::vector<Vector3>& v)
{
    Vector3 c(0, 0, 0);
    for (const auto& p : v) c += p;
    return v.empty() ? c : c / static_cast<float>(v.size());
}

std::vector<Vector3> RopablePositions(const Actor* b)
{
    std::vector<Vector3> out;
    for (const auto& rp : b->ar_ropables)
        if (rp.node != NODENUM_INVALID && rp.node < b->ar_num_nodes) out.push_back(b->ar_nodes[rp.node].AbsPosition);
    if (out.empty())
        for (int i = 0; i < b->ar_num_nodes; ++i) out.push_back(b->ar_nodes[i].AbsPosition);
    return out;
}

// Non-tyre ground-contact nodes of a trailer resting on the ground (support legs / feet)
int CountGroundSupports(const Actor* b)
{
    int n = 0;
    for (int i = 0; i < b->ar_num_nodes; ++i)
    {
        const node_t& nd = b->ar_nodes[i];
        if (!nd.nd_tyre_node && !nd.nd_rim_node && !nd.nd_no_ground_contact && nd.AbsPosition.y < 0.06f) n++;
    }
    return n;
}

// Emulates the player retracting trailer support legs / jacks (RoR F-keys): for every command pair whose beams touch a
// non-tyre node that rests on the ground, press the direction that lifts that node. Returns a short description.
std::string RaiseGroundSupports(RoRWorld& w, int idx, Guard& g, const std::vector<int>& actors)
{
    Actor* b = w.GetActorAt(idx);
    if (!b) return "";
    auto groundNodes = [&]() {
        std::set<int> out;
        for (int i = 0; i < b->ar_num_nodes; ++i)
        {
            const node_t& n = b->ar_nodes[i];
            if (!n.nd_tyre_node && !n.nd_rim_node && !n.nd_no_ground_contact && n.AbsPosition.y < 0.06f) out.insert(i);
        }
        return out;
    };
    const std::set<int> g0 = groundNodes();
    if (g0.empty()) return "no supports on ground";
    std::string done;
    for (const auto& cp : b->ar_command_pairs)
    {
        if (cp.isRotator || g.tripped) continue;
        std::set<int> beams = KeyBeams(b, cp.shortKey);
        for (int bb : KeyBeams(b, cp.longKey)) beams.insert(bb);
        std::set<int> touch;
        for (int bb : beams)
            for (node_t* n : {b->ar_beams[bb].p1, b->ar_beams[bb].p2})
                if (n && g0.count(n->pos)) touch.insert(n->pos);
        if (touch.empty()) continue;
        auto avgY = [&]() { float y = 0; for (int n : touch) y += b->ar_nodes[n].AbsPosition.y; return y / touch.size(); };
        const float y0 = avgY();
        b->SetCommandInput(cp.shortKey, 1.0f);
        StepChecked(w, Steps(3.0f), g, "raise supports", actors);
        b->SetCommandInput(cp.shortKey, 0.0f);
        int key = cp.shortKey;
        if (avgY() < y0 + 0.05f)
        {
            b->SetCommandInput(cp.longKey, 1.0f);
            StepChecked(w, Steps(6.0f), g, "raise supports", actors);
            b->SetCommandInput(cp.longKey, 0.0f);
            key = cp.longKey;
        }
        done += "'" + cp.description + "' key " + std::to_string(key) + " (Δy " + Fmt(avgY() - y0) + " m); ";
    }
    const std::set<int> g1 = groundNodes();
    return done + "ground supports " + std::to_string(g0.size()) + " -> " + std::to_string(g1.size());
}

// Upstream trigger-operated hook groups ('H' triggers, e.g. reachstacker twistlocks, T800 underlift lock): returns the
// command key whose beam drives a hook-lock trigger of `group` past its bound (0 = none).
int FindHookLockKey(const Actor* a, int group)
{
    for (const auto& tr : a->ar_triggers)
    {
        if (!tr.hookLock) continue;
        const bool viaLong = (tr.longBoundKey == group);
        const bool viaShort = (tr.shortBoundKey == group);
        if (!viaLong && !viaShort) continue;
        for (int k = 1; k <= MAX_COMMANDS; ++k)
            for (const auto& cb : a->ar_command_key[k].beams)
            {
                const beam_t& b = a->ar_beams[cb.cmb_beam_index];
                const bool same = (b.p1->pos == tr.nodeA && b.p2->pos == tr.nodeB) || (b.p1->pos == tr.nodeB && b.p2->pos == tr.nodeA);
                if (same && (viaLong ? !cb.cmb_is_contraction : cb.cmb_is_contraction)) return k;
            }
    }
    return 0;
}

// Max distance from each hook of `group` to the nearest node of its lockgroup on `b` (horizontal only if flat)
float HookToLockgroupDist(const Actor* a, const Actor* b, int group, const Vector3& shift, bool flat)
{
    float md = 0.0f;
    for (const auto& h : a->ar_hooks)
    {
        if (h.hookGroup != group || h.lockGroup < 0) continue;
        float bd = 1e9f;
        for (int i = 0; i < b->ar_num_nodes; ++i)
        {
            if (b->ar_nodes[i].nd_lockgroup != h.lockGroup) continue;
            Vector3 q = b->ar_nodes[i].AbsPosition + shift - a->ar_nodes[h.node].AbsPosition;
            if (flat) q.y = 0.0f;
            bd = std::min(bd, q.length());
        }
        md = std::max(md, bd);
    }
    return md;
}

void RunScenarioJob(const Scenario& sc, const std::string& pPath, const std::string& sPath, JobResult& r)
{
    // Scenarios marked `hard` cover fixed regressions (fleet report P1-P7): any functional warning fails the test.
    struct HardGuard
    {
        JobResult& r;
        bool hard;
        ~HardGuard()
        {
            if (!hard) return;
            for (const auto& wmsg : r.warnings) r.Fatal("regression: " + wmsg);
        }
    } hardGuard{r, sc.hard};
    r.kind = "scenario";
    r.name = sc.name;
    r.file = sc.primary + " + " + sc.secondary;
    r.category = sc.category;
    r.scenarioMode = ModeName(sc.mode);
    auto& M = r.scenarioMetrics;

    const std::string pText = ReadFile(pPath);
    std::string sText = ReadFile(sPath);
    RoRWorld w;
    if (!InitFlatWorld(w)) { r.Fatal("world init failed"); return; }
    if (!w.LoadVehicleFromText(pText, pPath)) { r.scenarioOutcome = "FAIL: primary did not load"; r.Warn(r.scenarioOutcome); return; }
    Actor* A = w.GetActorAt(0);
    FillStatic(r, A);
    Guard g{r, std::max(1.0f, TakeSnap(A).radius)};
    if (A->HasEngine()) A->SetParkingBrake(true);
    if (!StepChecked(w, Steps(2.0f), g, "primary settle", {0})) return;

    const int bi = w.SpawnAdditionalVehicleAt(sText, sPath, kStart + Vector3(0.0f, 0.0f, 40.0f), 0.0f);
    if (bi < 0) { r.scenarioOutcome = "FAIL: secondary did not load"; r.Warn(r.scenarioOutcome); return; }
    w.SetActiveActor(0);
    Actor* B = w.GetActorAt(bi);
    const float bRadius = std::max(1.0f, TakeSnap(B).radius);
    if (!StepChecked(w, Steps(1.0f), g, "secondary settle", {0, bi})) return;
    g.refRadius = std::max(g.refRadius, bRadius);
    M["secondary_nodes"] = std::to_string(B->ar_num_nodes);
    M["secondary_mass"] = Fmt(B->ar_total_mass, 0);

    if (!sc.rig.empty())
    {
        A->SetEngineRunning(true);
        for (const auto& step : sc.rig)
        {
            A->SetCommandInput(step.first, 1.0f);
            if (!StepChecked(w, Steps(step.second), g, "rig command " + std::to_string(step.first), {0, bi})) return;
            A->SetCommandInput(step.first, 0.0f);
        }
        if (!StepChecked(w, Steps(1.0f), g, "rig settle", {0, bi})) return;
        if (!A->ar_ties.empty() && A->ar_ties[0].rootNode < A->ar_num_nodes)
            M["rigged_tie_root_y"] = Fmt(A->ar_nodes[A->ar_ties[0].rootNode].AbsPosition.y);
    }

    const Vector3 fwd = A->GetDirection();
    const Vector3 aCenter = A->GetPosition();
    Vector3 delta(0, 0, 0);
    bool placed = false;
    std::string why;

    // ---- placement
    if (sc.mode == Mode::COUPLE)
    {
        // pick the secondary's pin (kingpin / drawbar) and the matching hook-only coupler on the primary
        int pinB = -1;
        for (int ci = 0; ci < static_cast<int>(B->ar_couplers.size()); ++ci)
        {
            const auto& c = B->ar_couplers[ci];
            if (c.isPin && (c.label == "Kingpin" || c.label == "Drawbar Hitch")) { pinB = ci; break; }
        }
        int hookA = -1;
        const bool kingpin = pinB >= 0 && B->ar_couplers[pinB].label == "Kingpin";
        float bestScore = 1e9f;
        for (int ci = 0; ci < static_cast<int>(A->ar_couplers.size()); ++ci)
        {
            const auto& c = A->ar_couplers[ci];
            if (!c.isHook || c.isPin) continue;
            float score = 0.0f;
            if (kingpin && c.label != "Fifth Wheel") score += 10.0f;
            if (!kingpin && c.label == "Fifth Wheel") score += 10.0f;
            // prefer couplers at the rear of the primary
            score += (A->GetCouplerWorldPos(ci) - aCenter).dotProduct(fwd);
            if (score < bestScore) { bestScore = score; hookA = ci; }
        }
        std::string labelsA, labelsB;
        for (const auto& c : A->ar_couplers) labelsA += c.label + ";";
        for (const auto& c : B->ar_couplers) labelsB += c.label + ";";
        M["couplers_primary"] = labelsA;
        M["couplers_secondary"] = labelsB;
        if (pinB < 0 || hookA < 0)
        {
            why = "no compatible coupler pair (primary: " + labelsA + " secondary: " + labelsB + ")";
        }
        else
        {
            delta = A->GetCouplerWorldPos(hookA) - B->GetCouplerWorldPos(pinB) + Vector3(0.0f, 0.08f, 0.0f);
            placed = true;
            M["coupler_primary"] = A->ar_couplers[hookA].label;
            M["coupler_secondary"] = B->ar_couplers[pinB].label;
        }
    }
    else if (sc.mode == Mode::HOOK && sc.raiseKey > 0)
    {
        // Spreader / lifting attachment: raise it, put the load on the ground underneath (best of 4 yaw angles so the
        // twistlock lockgroups line up), then lower the hooks onto the load.
        int group = sc.hookGroup;
        if (group == 0x7fffffff)
        {
            group = A->ar_hooks.empty() ? -1 : A->ar_hooks[0].hookGroup;
            for (const auto& h : A->ar_hooks)
                if (h.fromHooksSection) { group = h.hookGroup; break; }
        }
        M["hook_group"] = std::to_string(group);
        A->SetEngineRunning(true);
        A->SetCommandInput(sc.raiseKey, 1.0f);
        StepChecked(w, Steps(6.0f), g, "raise hooks", {0, bi});
        A->SetCommandInput(sc.raiseKey, 0.0f);
        auto centroid = [&](bool hooks) {
            Vector3 c(0, 0, 0);
            int n = 0;
            if (hooks)
            {
                for (const auto& h : A->ar_hooks)
                    if (h.hookGroup == group) { c += A->ar_nodes[h.node].AbsPosition; n++; }
            }
            else
            {
                std::set<int> lgs;
                for (const auto& h : A->ar_hooks)
                    if (h.hookGroup == group && h.lockGroup >= 0) lgs.insert(h.lockGroup);
                for (int i = 0; i < B->ar_num_nodes; ++i)
                    if (lgs.count(B->ar_nodes[i].nd_lockgroup)) { c += B->ar_nodes[i].AbsPosition; n++; }
            }
            return n ? c / static_cast<float>(n) : c;
        };
        float bestScore = 1e9f;
        int bestYaw = 0;
        for (int k = 0; k < 4; ++k)
        {
            const Vector3 hc = centroid(true), tc = centroid(false);
            const float sc4 = HookToLockgroupDist(A, B, group, Vector3(hc.x - tc.x, 0.0f, hc.z - tc.z), true);
            if (sc4 < bestScore) { bestScore = sc4; bestYaw = k; }
            B->TranslateAndRotateInPlace(Vector3::ZERO, Math::HALF_PI, false);
        }
        B->TranslateAndRotateInPlace(Vector3::ZERO, Math::HALF_PI * static_cast<float>(bestYaw), false);
        const Vector3 hc = centroid(true), tc = centroid(false);
        delta = Vector3(hc.x - tc.x, 0.0f, hc.z - tc.z);
        M["placement"] = "load on ground under raised hooks, yaw +" + std::to_string(bestYaw * 90) + " deg";
        placed = (bestScore < 1.0f);
        if (!placed) why = "hooks and load lockgroups do not line up (" + Fmt(bestScore) + " m)";
    }
    else if (sc.mode == Mode::HOOK)
    {
        if (A->ar_hooks.empty()) why = "primary has no hooks";
        else
        {
            int group = sc.hookGroup;
            if (group == 0x7fffffff)
            {
                group = A->ar_hooks[0].hookGroup;
                for (const auto& h : A->ar_hooks)
                    if (h.fromHooksSection) { group = h.hookGroup; break; }
            }
            M["hook_group"] = std::to_string(group);
            std::vector<Vector3> anchors, pairH, pairT;
            std::set<int> lgs;
            for (const auto& h : A->ar_hooks)
            {
                if (group != -1 && h.hookGroup != group) continue;
                if (h.node == NODENUM_INVALID || h.node >= A->ar_num_nodes) continue;
                anchors.push_back(A->ar_nodes[h.node].AbsPosition);
                if (h.lockGroup >= 0)
                {
                    std::vector<Vector3> tg;
                    for (int ni = 0; ni < B->ar_num_nodes; ++ni)
                        if (B->ar_nodes[ni].nd_lockgroup == h.lockGroup) tg.push_back(B->ar_nodes[ni].AbsPosition);
                    if (!tg.empty())
                    {
                        pairH.push_back(A->ar_nodes[h.node].AbsPosition);
                        pairT.push_back(Centroid(tg));
                        lgs.insert(h.lockGroup);
                    }
                }
            }
            M["hook_count"] = std::to_string(anchors.size());
            if (anchors.empty()) why = "no hook nodes in group";
            else if (!pairH.empty())
            {
                // lockgroup-matched placement (twistlocks / quick couplers)
                delta = Centroid(pairH) - Centroid(pairT);
                placed = true;
                M["placement"] = "lockgroup-matched (" + std::to_string(lgs.size()) + " groups)";
            }
            else
            {
                const Vector3 aC = Centroid(anchors);
                const bool rear = (aC - aCenter).dotProduct(fwd) < 0.0f;
                const auto targets = RopablePositions(B);
                const Vector3 bC = B->GetPosition();
                int best = -1;
                float bestProj = 0.0f;
                for (int i = 0; i < static_cast<int>(targets.size()); ++i)
                {
                    const float proj = (targets[i] - bC).dotProduct(fwd) * (rear ? 1.0f : -1.0f);
                    if (best < 0 || proj > bestProj) { best = i; bestProj = proj; }
                }
                delta = aC - targets[best] - Vector3(0.0f, 0.05f, 0.0f);
                placed = true;
                M["placement"] = std::string(rear ? "behind" : "in front of") + " primary, nearest ropable at hook centroid";
            }
        }
    }
    else // ties
    {
        if (A->ar_ties.empty()) why = "primary has no ties";
        else
        {
            std::vector<Vector3> roots;
            float reach = 0.0f;
            for (const auto& t : A->ar_ties)
                if (t.rootNode != NODENUM_INVALID && t.rootNode < A->ar_num_nodes)
                {
                    roots.push_back(A->ar_nodes[t.rootNode].AbsPosition);
                    reach = std::max(reach, t.maxReachLength);
                }
            M["tie_count"] = std::to_string(roots.size());
            M["tie_reach"] = Fmt(reach);
            const Vector3 rC = Centroid(roots);
            const Snap bs = TakeSnap(B);
            const auto targets = RopablePositions(B);
            if (sc.mode == Mode::TIE_BELOW)
            {
                const Vector3 tC = Centroid(targets);
                float tTop = -1e9f;
                for (const auto& p : targets) tTop = std::max(tTop, p.y);
                if (sc.lowerKey > 0)
                {
                    // crane: the load stands on the ground under the hook; the hook is lowered to it before tying
                    delta = Vector3(rC.x - tC.x, 0.05f - bs.minY, rC.z - tC.z);
                    M["placement"] = "load on the ground under the hook";
                }
                else
                {
                // hang the load with its ropables ~40% of the tie reach below the hook block
                const float drop = std::min(std::max(1.0f, reach * 0.4f), 3.0f);
                delta = Vector3(rC.x - tC.x, (rC.y - drop) - tTop, rC.z - tC.z);
                // never push the load into the ground
                if (bs.minY + delta.y < 0.05f) delta.y = 0.05f - bs.minY;
                M["placement"] = "load centred under tie roots, " + Fmt(drop) + " m below";
                }
            }
            else if (sc.mode == Mode::TIE_ON_TOP)
            {
                float topY = -1e9f;
                for (const auto& p : roots) topY = std::max(topY, p.y);
                delta = Vector3(rC.x - bs.avg.x, (topY + 0.15f) - bs.minY, rC.z - bs.avg.z);
                M["placement"] = "load centred over tie roots, bottom " + Fmt(topY + 0.15f) + " m";
            }
            else // TIE_BEHIND
            {
                // Tow at the rear when the primary has rear ties (a K-700 has one tie at each end): only the roots on
                // the towing end take part in the placement.
                std::vector<Vector3> endRoots;
                for (const auto& p : roots) if ((p - aCenter).dotProduct(fwd) < 0.0f) endRoots.push_back(p);
                const bool rear = !endRoots.empty();
                if (!rear) endRoots = roots;
                const Vector3 rC = Centroid(endRoots);
                const Vector3 dir = rear ? -fwd : fwd;
                int best = -1;
                float bestProj = 0.0f;
                for (int i = 0; i < static_cast<int>(targets.size()); ++i)
                {
                    const float proj = -(targets[i] - bs.avg).dotProduct(dir); // nearest end of the load towards the truck
                    if (best < 0 || proj > bestProj) { best = i; bestProj = proj; }
                }
                // Like a player backing up to the car: shrink the gap until every tie root has a ropable within
                // 90% of its reach (upstream ties only grab ropables within max_reach_length), never closer than 0.25 m.
                float gap = std::max(0.5f, std::min(reach * 0.6f, 3.0f));
                float worst = 0.0f;
                for (; ; gap -= 0.05f)
                {
                    const Vector3 want = rC + dir * gap;
                    delta = Vector3(want.x - targets[best].x, 0.0f, want.z - targets[best].z);
                    worst = 0.0f;
                    for (const auto& t : A->ar_ties)
                    {
                        if (t.rootNode == NODENUM_INVALID || t.rootNode >= A->ar_num_nodes) continue;
                        if (((A->ar_nodes[t.rootNode].AbsPosition - aCenter).dotProduct(fwd) < 0.0f) != rear) continue;
                        float nearest = 1e9f;
                        for (const auto& p : targets)
                            nearest = std::min(nearest, (p + delta - A->ar_nodes[t.rootNode].AbsPosition).length() / t.maxReachLength);
                        worst = std::max(worst, nearest);
                    }
                    if (worst <= 0.9f || gap <= 0.25f) break;
                }
                M["placement"] = std::string(rear ? "behind" : "in front of") + " primary, gap " + Fmt(gap) + " m (worst root->ropable " + Fmt(worst * 100.0f, 0) + "% of reach)";
            }
            placed = true;
        }
    }

    if (!placed)
    {
        r.scenarioOutcome = "SKIP: " + why;
        r.Warn("scenario not feasible: " + why);
        return;
    }

    M["move_delta"] = "(" + Fmt(delta.x) + "," + Fmt(delta.y) + "," + Fmt(delta.z) + ")";
    B->TranslateAndRotateInPlace(delta, 0.0f, false);
    const float bY0 = TakeSnap(B).minY;

    // ---- lock
    int lockResult = 0;
    if (sc.mode == Mode::COUPLE) lockResult = w.ArmOrLockAllCouplers(0);
    else if (sc.mode == Mode::HOOK)
    {
        const int group = std::atoi(M["hook_group"].c_str());
        if (sc.lowerKey > 0)
        {
            // lower the hooks onto the load until every hook is within 0.35 m of its lockgroup node (max 20 s)
            StepChecked(w, Steps(1.0f), g, "load settle", {0, bi});
            for (int it = 0; it < 160 && !g.tripped; ++it)
            {
                if (HookToLockgroupDist(A, B, group, Vector3::ZERO, false) < 0.35f) break;
                A->SetCommandInput(sc.lowerKey, 1.0f);
                StepChecked(w, Steps(0.125f), g, "lower hooks", {0, bi});
                A->SetCommandInput(sc.lowerKey, 0.0f);
            }
            M["hook_to_lockgroup_dist"] = Fmt(HookToLockgroupDist(A, B, group, Vector3::ZERO, false));
        }
        // Trigger-operated hook groups (group <= -2) are locked like the player does it: drive the command that moves
        // the 'H' trigger beam past its bound (upstream HOOK_LOCK request). Other groups use the L-key toggle.
        const int lockKey = (group <= -2) ? FindHookLockKey(A, group) : 0;
        M["hook_lock_key"] = std::to_string(lockKey);
        if (lockKey > 0)
        {
            A->SetEngineRunning(true);
            A->SetCommandInput(lockKey, 1.0f);
            StepChecked(w, Steps(2.0f), g, "hook lock command", {0, bi});
            A->SetCommandInput(lockKey, 0.0f);
            StepChecked(w, Steps(0.5f), g, "hook lock command", {0, bi});
            for (const auto& lk : w.GetHookLocks())
                if (lk.actorA == 0 && lk.actorB == bi && lk.state >= 1) lockResult++;
        }
        else
            lockResult = w.ToggleHooksForActor(0, group);
    }
    else
    {
        if (sc.mode == Mode::TIE_BELOW && sc.lowerKey > 0 && !A->ar_ties.empty())
        {
            // lower the hook until every sling can reach a ropable (upstream ties only grab within max_reach_length)
            const auto& t0 = A->ar_ties[0];
            auto maxDist = [&]() {
                float m = 0.0f;
                for (const auto& rp : B->ar_ropables)
                    m = std::max(m, (B->ar_nodes[rp.node].AbsPosition - A->ar_nodes[t0.rootNode].AbsPosition).length());
                return m;
            };
            StepChecked(w, Steps(1.0f), g, "load settle", {0, bi});
            M["hook_to_ropables_before"] = Fmt(maxDist());
            for (int it = 0; it < 480 && !g.tripped && maxDist() > 0.92f * t0.maxReachLength; ++it)
            {
                A->SetCommandInput(sc.lowerKey, 1.0f);
                StepChecked(w, Steps(0.25f), g, "lower hook", {0, bi});
            }
            A->SetCommandInput(sc.lowerKey, 0.0f);
            StepChecked(w, Steps(0.5f), g, "lower hook", {0, bi});
            M["hook_to_ropables_lowered"] = Fmt(maxDist());
        }
        lockResult = w.ToggleTiesForActor(0, -1);
        if (sc.mode == Mode::TIE_BELOW && sc.raiseKey > 0)
        {
            // hoist until the load leaves the ground (max 60 s)
            float hoisted = 0.0f;
            for (int it = 0; it < 240 && !g.tripped && TakeSnap(B).minY < 0.3f; ++it)
            {
                A->SetCommandInput(sc.raiseKey, 1.0f);
                StepChecked(w, Steps(0.25f), g, "hoist", {0, bi});
                hoisted += 0.25f;
            }
            A->SetCommandInput(sc.raiseKey, 0.0f);
            M["hoist_s"] = Fmt(hoisted, 1);
        }
    }
    M["lock_call_result"] = std::to_string(lockResult);

    auto countState = [&](int& coupled, int& hookLocked, int& hookPre, int& tethers) {
        coupled = 0; hookLocked = 0; hookPre = 0; tethers = 0;
        for (const auto& lk : w.GetCouplerLocks())
            if (lk.locked && ((lk.actorA == 0 && lk.actorB == bi) || (lk.actorA == bi && lk.actorB == 0))) coupled++;
        for (const auto& lk : w.GetHookLocks())
            if (lk.actorA == 0 && lk.actorB == bi) { if (lk.state == 2) hookLocked++; else if (lk.state == 1) hookPre++; }
        for (const auto& t : w.GetTethers())
            if (t.active && !t.broken && ((t.actorA == 0 && t.actorB == bi) || (t.actorA == bi && t.actorB == 0))) tethers++;
    };
    int c0, h0, p0, t0;
    countState(c0, h0, p0, t0);
    M["after_lock"] = "couplers=" + std::to_string(c0) + " hooksLocked=" + std::to_string(h0) + " hooksPrelock=" + std::to_string(p0) + " tethers=" + std::to_string(t0);

    // ---- hold 3 s
    if (!StepChecked(w, Steps(3.0f), g, "attached hold", {0, bi})) { r.scenarioOutcome = "EXPLODE"; return; }
    int c1, h1, p1, t1;
    countState(c1, h1, p1, t1);
    const Snap sb = TakeSnap(B);
    M["after_3s"] = "couplers=" + std::to_string(c1) + " hooksLocked=" + std::to_string(h1) + " hooksPrelock=" + std::to_string(p1) + " tethers=" + std::to_string(t1);
    M["secondary_minY_before"] = Fmt(bY0);
    M["secondary_minY_after"] = Fmt(sb.minY);
    M["broken_primary"] = std::to_string(A->GetBrokenBeamCount());
    M["broken_secondary"] = std::to_string(B->GetBrokenBeamCount());
    const bool attached = (c1 + h1 + p1 + t1) > 0;
    std::string outcome = attached ? "ATTACHED" : "NOT ATTACHED";
    if (sc.expectNoLock)
    {
        if (attached) r.Warn("scenario: attached although the hook/node lockgroups forbid it (upstream hookToggle lockgroup filter)");
        else outcome += " (as expected: lockgroups do not match)";
        r.scenarioOutcome = outcome;
        return;
    }
    if (!attached) r.Warn("scenario: nothing attached after lock (" + M["after_lock"] + ", lock call returned " + std::to_string(lockResult) + ")");
    if (attached && sc.mode == Mode::TIE_BELOW)
    {
        const bool lifted = sb.minY > 0.15f;
        outcome += lifted ? ", load held in air" : ", load on ground";
        if (!lifted) r.Warn("scenario: crane did not hold the load off the ground (min y " + Fmt(sb.minY) + ")");
    }
    if (attached && sc.mode == Mode::HOOK && !sc.driveAfter && bY0 > 0.3f)
    {
        const bool held = sb.minY > 0.15f;
        outcome += held ? ", load held" : ", load dropped";
        if (!held) r.Warn("scenario: hooked load dropped to the ground (min y " + Fmt(sb.minY) + ")");
    }
    if (attached && sc.mode == Mode::HOOK && sc.raiseKey > 0 && !g.tripped)
    {
        // lift the load with the attachment
        A->SetCommandInput(sc.raiseKey, 1.0f);
        StepChecked(w, Steps(4.0f), g, "lift load", {0, bi});
        A->SetCommandInput(sc.raiseKey, 0.0f);
        StepChecked(w, Steps(2.0f), g, "hold lifted load", {0, bi});
        const float liftY = TakeSnap(B).minY;
        M["lifted_load_minY"] = Fmt(liftY);
        if (liftY > 0.3f) outcome += ", load lifted (min y " + Fmt(liftY) + " m)";
        else
        {
            outcome += ", load not lifted";
            r.Warn("scenario: load was not lifted off the ground (min y " + Fmt(liftY) + ")");
        }
    }

    // ---- drive with the load
    if (sc.driveAfter && A->HasEngine() && A->ar_num_wheels >= 2 && !g.tripped)
    {
        if (sc.mode == Mode::COUPLE)
        {
            // P5: coupling must retract the trailer's support legs by itself (Actor::SetLandingLegsExtended, also for
            // undescribed commands via the geometric leg detection)
            const int legPair = B->FindLandingLegCommandPair();
            M["landing_leg_pair"] = legPair >= 0 ? ("'" + B->ar_command_pairs[legPair].description + "' keys " +
                std::to_string(B->ar_command_pairs[legPair].shortKey) + "/" + std::to_string(B->ar_command_pairs[legPair].longKey)) : "none";
            StepChecked(w, Steps(2.0f), g, "auto-retract legs", {0, bi});
            const int sup = CountGroundSupports(B);
            M["ground_supports_after_coupling"] = std::to_string(sup);
            if (sup > 0) r.Warn("scenario: " + std::to_string(sup) + " trailer support node(s) still on the ground 5 s after coupling (legs not auto-retracted)");
            M["supports"] = RaiseGroundSupports(w, bi, g, {0, bi});
            if (g.tripped) { r.scenarioOutcome = outcome + ", EXPLODE while raising supports"; return; }
        }
        const Vector3 pa0 = A->GetPosition();
        const Vector3 pb0 = B->GetPosition();
        A->SetEngineRunning(true);
        A->SetParkingBrake(false);
        A->SetReverse(false);
        A->SetBrake(0.0f);
        A->SetThrottle(0.6f);
        if (!StepChecked(w, Steps(6.0f), g, "drive with load", {0, bi})) { r.scenarioOutcome = outcome + ", EXPLODE while driving"; return; }
        const float da = (A->GetPosition() - pa0).dotProduct(fwd);
        const float db = (B->GetPosition() - pb0).dotProduct(fwd);
        int c2, h2, p2, t2;
        countState(c2, h2, p2, t2);
        M["drive_primary_m"] = Fmt(da);
        M["drive_secondary_m"] = Fmt(db);
        M["after_drive"] = "couplers=" + std::to_string(c2) + " hooksLocked=" + std::to_string(h2) + " hooksPrelock=" + std::to_string(p2) + " tethers=" + std::to_string(t2);
        M["speed_kmh"] = Fmt(A->GetSpeedKmh(), 1);
        if (da < 2.0f)
        {
            outcome += ", truck could not pull (" + Fmt(da, 1) + " m)";
            r.Warn("scenario: primary moved only " + Fmt(da, 1) + " m with the load attached");
        }
        else if (db < 0.6f * da)
        {
            outcome += ", load left behind (" + Fmt(db, 1) + "/" + Fmt(da, 1) + " m)";
            r.Warn("scenario: load did not follow (secondary " + Fmt(db, 1) + " m vs primary " + Fmt(da, 1) + " m)");
        }
        else outcome += ", load follows (" + Fmt(db, 1) + "/" + Fmt(da, 1) + " m)";
        if (sc.mode == Mode::TIE_ON_TOP)
        {
            const Snap sb2 = TakeSnap(B);
            // Judge the car by its wheels: a light trim part (bumper skin, lamp) torn off by a strap may lie on the
            // ground without the car having left the bed.
            float tyreMin = 1e9f;
            for (int i = 0; i < B->ar_num_nodes; ++i)
                if (B->ar_nodes[i].nd_tyre_node || B->ar_nodes[i].nd_rim_node) tyreMin = std::min(tyreMin, B->ar_nodes[i].AbsPosition.y);
            if (tyreMin > 1e8f) tyreMin = sb2.minY;
            M["secondary_wheel_minY_after"] = Fmt(tyreMin);
            if (tyreMin < 0.3f) { outcome += ", car fell off bed"; r.Warn("scenario: car fell off the carrier bed (lowest wheel node y " + Fmt(tyreMin) + ")"); }
            else outcome += ", car stays on bed (wheels at y " + Fmt(tyreMin) + ")";
        }
    }
    r.scenarioOutcome = outcome;
}

// ------------------------------------------------------------------------------------------------
// Serialisation (child -> parent)
// ------------------------------------------------------------------------------------------------

std::string StatusOf(const JobResult& r)
{
    if (!r.fatals.empty()) return "FAIL";
    if (!r.loaded) return "NOLOAD";
    if (!r.warnings.empty()) return "WARN";
    return "OK";
}

std::string ToJson(const JobResult& r)
{
    std::ostringstream o;
    o << "{\"name\":" << JStr(r.name) << ",\"kind\":" << JStr(r.kind) << ",\"file\":" << JStr(r.file)
      << ",\"config\":" << JStr(r.config) << ",\"category\":" << JStr(r.category) << ",\"status\":" << JStr(StatusOf(r))
      << ",\"loaded\":" << (r.loaded ? "true" : "false") << ",\"type\":" << JStr(r.actorType)
      << ",\"nodes\":" << r.nodes << ",\"beams\":" << r.beams << ",\"wheels\":" << r.wheels << ",\"shocks\":" << r.shocks
      << ",\"hydros\":" << r.hydros << ",\"rotators\":" << r.rotators << ",\"command_pairs\":" << r.commandPairs
      << ",\"hooks\":" << r.hooks << ",\"ties\":" << r.ties << ",\"ropes\":" << r.ropes << ",\"ropables\":" << r.ropables
      << ",\"couplers\":" << r.couplers << ",\"slidenodes\":" << r.slidenodes << ",\"mass\":" << JNum(r.mass)
      << ",\"has_engine\":" << (r.hasEngine ? "true" : "false")
      << ",\"settle\":{\"spawn_height\":" << JNum(r.spawnHeight) << ",\"rest_height\":" << JNum(r.restHeight)
      << ",\"min_node_y\":" << JNum(r.minNodeY) << ",\"spawn_radius\":" << JNum(r.spawnRadius) << ",\"radius\":" << JNum(r.settleRadius)
      << ",\"broken\":" << r.brokenSettle << ",\"contacts\":" << r.contactsSettle << ",\"up_y\":" << JNum(r.upY)
      << ",\"max_speed\":" << JNum(r.settleMaxSpeed) << "}"
      << ",\"drive\":{\"tested\":" << (r.driveTested ? "true" : "false") << ",\"speed_kmh\":" << JNum(r.driveSpeedKmh)
      << ",\"dist\":" << JNum(r.driveDist) << ",\"gear\":" << r.driveGear << ",\"rpm\":" << JNum(r.driveRpm)
      << ",\"brake_speed_kmh\":" << JNum(r.brakeSpeedKmh) << ",\"broken\":" << r.brokenDrive << "}"
      << ",\"lite\":{\"tested\":" << (r.liteTested ? "true" : "false") << ",\"active\":" << (r.liteActive ? "true" : "false")
      << ",\"speed_kmh\":" << JNum(r.liteSpeedKmh) << ",\"dist\":" << JNum(r.liteDist) << "}"
      << ",\"commands\":[";
    for (size_t i = 0; i < r.cmds.size(); ++i)
    {
        const auto& c = r.cmds[i];
        if (i) o << ",";
        o << "{\"label\":" << JStr(c.label) << ",\"keys\":[" << c.shortKey << "," << c.longKey << "],\"rotator\":" << (c.isRotator ? "true" : "false")
          << ",\"beams\":" << c.numBeams << ",\"rotators\":" << c.numRotators << ",\"verdict\":" << JStr(c.verdict) << ",\"dirs\":[";
        for (int d = 0; d < 2; ++d)
        {
            if (d) o << ",";
            o << "{\"key\":" << c.dirs[d].key << ",\"cmd_delta\":" << JNum(c.dirs[d].cmdDelta) << ",\"real_delta\":" << JNum(c.dirs[d].actDelta)
              << ",\"rot_cmd_deg\":" << JNum(c.dirs[d].rotCmdDeg) << ",\"rot_real_deg\":" << JNum(c.dirs[d].rotActDeg)
              << ",\"broken\":" << c.dirs[d].brokenDelta << "}";
        }
        o << "]}";
    }
    o << "],\"scenario\":{\"mode\":" << JStr(r.scenarioMode) << ",\"outcome\":" << JStr(r.scenarioOutcome) << ",\"metrics\":{";
    bool first = true;
    for (const auto& kv : r.scenarioMetrics)
    {
        if (!first) o << ",";
        first = false;
        o << JStr(kv.first) << ":" << JStr(kv.second);
    }
    o << "}},\"warnings\":[";
    for (size_t i = 0; i < r.warnings.size(); ++i) o << (i ? "," : "") << JStr(r.warnings[i]);
    o << "],\"fatals\":[";
    for (size_t i = 0; i < r.fatals.size(); ++i) o << (i ? "," : "") << JStr(r.fatals[i]);
    o << "],\"wall_s\":" << JNum(static_cast<float>(r.wallSeconds)) << "}";
    return o.str();
}

std::string VehicleRow(const JobResult& r)
{
    std::ostringstream o;
    o << "| " << MdEsc(r.name) << " | " << r.category << " | " << StatusOf(r) << " | ";
    if (!r.loaded) { o << "- | - | - | - | - | - | - |"; return o.str(); }
    o << r.nodes << "/" << r.beams << "/" << r.wheels << " | " << Fmt(r.mass / 1000.0f, 1) << " t | "
      << Fmt(r.restHeight) << " m (min " << Fmt(r.minNodeY) << ", brk " << r.brokenSettle << ") | ";
    if (r.driveTested) o << Fmt(r.driveSpeedKmh, 1) << " km/h / " << Fmt(r.driveDist, 1) << " m, brake→" << Fmt(r.brakeSpeedKmh, 1);
    else o << "-";
    o << " | ";
    if (r.liteTested) o << Fmt(r.liteSpeedKmh, 1) << " km/h" << (r.liteActive ? "" : " (FULL forced)");
    else o << "-";
    o << " | ";
    if (!r.cmds.empty())
        o << r.cmdOk << " ok / " << r.cmdStuck << " stuck / " << r.cmdNoop << " no-move / " << r.cmdBreak << " breaks (of " << r.cmds.size() << ")";
    else o << "-";
    o << " | " << r.hooks << "/" << r.ties << "/" << r.ropables << "/" << r.couplers << " |";
    return o.str();
}

std::string ScenarioRow(const JobResult& r)
{
    std::ostringstream o;
    o << "| " << MdEsc(r.name) << " | " << r.category << " | " << r.scenarioMode << " | " << StatusOf(r) << " | " << MdEsc(r.scenarioOutcome) << " | ";
    for (const char* k : {"after_lock", "after_3s", "after_drive"})
    {
        auto it = r.scenarioMetrics.find(k);
        if (it != r.scenarioMetrics.end()) o << k << ": " << it->second << "; ";
    }
    o << " |";
    return o.str();
}

std::string Details(const JobResult& r)
{
    std::ostringstream o;
    o << "#### " << r.name << " — " << StatusOf(r) << "\n\n";
    o << "- file: `" << r.file << "`" << (r.config.empty() ? "" : "  config: `" + r.config + "`") << "\n";
    if (r.loaded)
        o << "- type " << r.actorType << ", nodes " << r.nodes << ", beams " << r.beams << ", wheels " << r.wheels << ", shocks " << r.shocks
          << ", hydros " << r.hydros << ", rotators " << r.rotators << ", command pairs " << r.commandPairs << ", hooks " << r.hooks
          << ", ties " << r.ties << ", ropes " << r.ropes << ", ropables " << r.ropables << ", couplers " << r.couplers
          << ", slidenodes " << r.slidenodes << ", mass " << Fmt(r.mass, 0) << " kg\n";
    if (r.kind == "vehicle" && r.loaded)
    {
        o << "- settle: spawn h " << Fmt(r.spawnHeight) << " m → rest h " << Fmt(r.restHeight) << " m, min contact node " << Fmt(r.minNodeY)
          << " m, broken " << r.brokenSettle << ", contacts " << r.contactsSettle << ", up.y " << Fmt(r.upY) << ", max node speed " << Fmt(r.settleMaxSpeed) << " m/s\n";
        if (r.driveTested)
            o << "- drive FULL: " << Fmt(r.driveSpeedKmh, 1) << " km/h, " << Fmt(r.driveDist, 1) << " m, gear " << r.driveGear << ", rpm " << Fmt(r.driveRpm, 0)
              << "; after 3 s brake " << Fmt(r.brakeSpeedKmh, 1) << " km/h\n";
        if (r.liteTested)
            o << "- drive LITE: " << Fmt(r.liteSpeedKmh, 1) << " km/h, " << Fmt(r.liteDist, 1) << " m (lite solver active: " << (r.liteActive ? "yes" : "no, full physics forced") << ")\n";
        for (const auto& kv : r.scenarioMetrics) o << "- " << kv.first << ": " << kv.second << "\n";
    }
    if (r.kind == "scenario")
    {
        o << "- mode " << r.scenarioMode << " → **" << r.scenarioOutcome << "**\n";
        for (const auto& kv : r.scenarioMetrics) o << "  - " << kv.first << ": " << kv.second << "\n";
    }
    if (!r.cmds.empty())
    {
        o << "\n| command | keys | beams/rot | dir1 cmdΔ / realΔ (m) | dir2 cmdΔ / realΔ (m) | rot cmd/real (°) | broken | verdict |\n";
        o << "|---|---|---|---|---|---|---|---|\n";
        for (const auto& c : r.cmds)
        {
            o << "| " << MdEsc(c.label) << " | " << c.shortKey << "/" << c.longKey << (c.is1Press ? " (1press)" : "") << " | " << c.numBeams << "/" << c.numRotators << " | "
              << Fmt(c.dirs[0].cmdDelta, 3) << " / " << Fmt(c.dirs[0].actDelta, 3) << " | " << Fmt(c.dirs[1].cmdDelta, 3) << " / " << Fmt(c.dirs[1].actDelta, 3) << " | "
              << Fmt(std::max(c.dirs[0].rotCmdDeg, c.dirs[1].rotCmdDeg), 1) << " / " << Fmt(std::max(c.dirs[0].rotActDeg, c.dirs[1].rotActDeg), 1) << " | "
              << (c.dirs[0].brokenDelta + c.dirs[1].brokenDelta) << " | " << c.verdict << " |\n";
        }
        o << "\n";
    }
    for (const auto& f : r.fatals) o << "- **FATAL**: " << f << "\n";
    for (const auto& wv : r.warnings) o << "- warning: " << wv << "\n";
    o << "\n";
    return o.str();
}

// ------------------------------------------------------------------------------------------------
// Job list + process runner
// ------------------------------------------------------------------------------------------------

struct Job
{
    std::string display;
    bool scenario = false;
    std::string path, rel, cfg;     // vehicle
    int scenarioIdx = -1;
    std::string pPath, sPath;      // scenario
};

struct Outcome
{
    std::string status;  // OK WARN FAIL NOLOAD CRASH TIMEOUT
    std::string json;
    std::string row;
    std::string details;
    std::string category;
    bool scenario = false;
    std::string display;
};

void ExecuteJob(const Job& j, JobResult& r)
{
    const auto t0 = std::chrono::steady_clock::now();
    if (j.scenario)
        RunScenarioJob(AllScenarios()[static_cast<size_t>(j.scenarioIdx)], j.pPath, j.sPath, r);
    else
        RunVehicleJob(j.path, j.rel, j.cfg, r);
    r.wallSeconds = std::chrono::duration<double>(std::chrono::steady_clock::now() - t0).count();
}

void WriteOutcomeFile(const std::string& file, const JobResult& r, bool scenario)
{
    std::ofstream of(file, std::ios::binary);
    of << StatusOf(r) << "\n" << r.category << "\n" << (scenario ? ScenarioRow(r) : VehicleRow(r)) << "\n" << ToJson(r) << "\n" << Details(r);
}

Outcome ReadOutcomeFile(const std::string& file)
{
    Outcome o;
    std::ifstream ifs(file, std::ios::binary);
    std::getline(ifs, o.status);
    std::getline(ifs, o.category);
    std::getline(ifs, o.row);
    std::getline(ifs, o.json);
    std::ostringstream rest;
    rest << ifs.rdbuf();
    o.details = rest.str();
    return o;
}

Outcome CrashOutcome(const Job& j, const std::string& status, const std::string& what)
{
    JobResult r;
    r.name = j.display;
    r.file = j.scenario ? j.display : j.rel;
    r.category = j.scenario ? AllScenarios()[static_cast<size_t>(j.scenarioIdx)].category : Category(j.rel);
    r.config = j.cfg;
    r.kind = j.scenario ? "scenario" : "vehicle";
    r.Fatal(what);
    Outcome o;
    o.status = status;
    o.category = r.category;
    o.row = "| " + MdEsc(j.display) + " | " + r.category + " | **" + status + "** | " + MdEsc(what) + " |";
    o.json = ToJson(r);
    o.details = Details(r);
    return o;
}

} // namespace

int main()
{
    const char* envDir = std::getenv("RIXOF_TEST_MODS_DIR");
    const std::string modsDir = envDir ? envDir : ROR_DEFAULT_TEST_MODS_DIR;
    if (!fs::is_directory(modsDir))
    {
        std::cout << "SKIP: test-mods directory not found (" << modsDir << "); set RIXOF_TEST_MODS_DIR to enable the mod fleet test\n";
        return 0;
    }

    const std::string assetsDir = ROR_ASSETS_DIR;
    g_gmCfg = ReadFile(assetsDir + "/config/simple2_groundmodel.cfg");
    g_tqCfg = ReadFile(assetsDir + "/config/torque_models.cfg");
    g_inCfg = ReadFile(assetsDir + "/config/inertia_models.cfg");
    if (g_gmCfg.empty())
    {
        std::cerr << "cannot read ground model config from " << assetsDir << "\n";
        return 1;
    }

    // ---- scan roots: <mods>/ plus extra dirs (each extra dir is addressed as "<dirname>/...")
    std::vector<std::pair<std::string, std::string>> roots; // (absolute dir, prefix)
    roots.push_back({modsDir, ""});
    std::string extra = std::getenv("RIXOF_TEST_MODS_EXTRA") ? std::getenv("RIXOF_TEST_MODS_EXTRA") : ROR_DEFAULT_TEST_MODS_EXTRA;
    {
        std::stringstream ss(extra);
        std::string d;
        while (std::getline(ss, d, ':'))
            if (!d.empty() && fs::is_directory(d))
                roots.push_back({d, fs::path(d).filename().string() + "/"});
    }
    auto resolve = [&](const std::string& rel) -> std::string {
        for (const auto& rt : roots)
        {
            if (!rt.second.empty() && rel.rfind(rt.second, 0) == 0)
            {
                fs::path p = fs::path(rt.first) / rel.substr(rt.second.size());
                if (fs::exists(p)) return p.string();
            }
            fs::path p = fs::path(rt.first) / rel;
            if (fs::exists(p)) return p.string();
        }
        return {};
    };

    std::string filter = std::getenv("RIXOF_FLEET_FILTER") ? Lower(std::getenv("RIXOF_FLEET_FILTER")) : "";
    const bool noScen = std::getenv("RIXOF_FLEET_NO_SCENARIOS") != nullptr;
    const bool noVeh = std::getenv("RIXOF_FLEET_NO_VEHICLES") != nullptr;

    std::vector<Job> jobs;
    std::set<std::string> seenHashes;
    int dupSkipped = 0;
    static const std::set<std::string> exts = {".truck", ".trailer", ".load", ".car", ".machine", ".boat"};
    if (!noVeh)
    {
        for (const auto& rt : roots)
        {
            std::vector<fs::path> files;
            for (auto it = fs::recursive_directory_iterator(rt.first, fs::directory_options::skip_permission_denied);
                 it != fs::recursive_directory_iterator(); ++it)
            {
                if (!it->is_regular_file()) continue;
                if (exts.count(Lower(it->path().extension().string()))) files.push_back(it->path());
            }
            std::sort(files.begin(), files.end());
            for (const auto& f : files)
            {
                const std::string rel = rt.second + fs::relative(f, rt.first).generic_string();
                const std::string text = ReadFile(f.string());
                const std::string h = std::to_string(std::hash<std::string>{}(text)) + ":" + f.filename().string();
                if (!seenHashes.insert(h).second) { dupSkipped++; continue; }
                if (!filter.empty() && Lower(rel).find(filter) == std::string::npos) continue;
                const auto cfgs = FindSectionConfigs(text);
                if (cfgs.empty())
                    jobs.push_back({rel, false, f.string(), rel, "", -1, "", ""});
                else
                {
                    for (const auto& c : cfgs)
                        jobs.push_back({rel + " [" + c + "]", false, f.string(), rel, c, -1, "", ""});
                    jobs.push_back({rel + " [(raw)]", false, f.string(), rel, "(raw)", -1, "", ""});
                }
            }
        }
    }
    int scenSkipped = 0;
    if (!noScen)
    {
        const auto scs = AllScenarios();
        for (size_t i = 0; i < scs.size(); ++i)
        {
            if (!filter.empty() && Lower(scs[i].name + " " + scs[i].primary + " " + scs[i].secondary).find(filter) == std::string::npos) continue;
            const std::string pp = resolve(scs[i].primary), sp = resolve(scs[i].secondary);
            if (pp.empty() || sp.empty()) { scenSkipped++; std::cout << "  (scenario skipped, content missing: " << scs[i].name << ")\n"; continue; }
            Job j;
            j.display = "SCENARIO: " + scs[i].name;
            j.scenario = true;
            j.scenarioIdx = static_cast<int>(i);
            j.pPath = pp;
            j.sPath = sp;
            jobs.push_back(j);
        }
    }

    std::cout << "Mod fleet test: " << jobs.size() << " jobs from " << roots.size() << " root(s) (" << dupSkipped
              << " duplicate files skipped, " << scenSkipped << " scenarios without content)\n";

    const int maxPar = std::max(1, std::getenv("RIXOF_FLEET_JOBS") ? std::atoi(std::getenv("RIXOF_FLEET_JOBS")) : 3);
    const int timeoutS = std::max(30, std::getenv("RIXOF_FLEET_TIMEOUT") ? std::atoi(std::getenv("RIXOF_FLEET_TIMEOUT")) : 900);
    std::vector<Outcome> outcomes(jobs.size());

#if FLEET_HAVE_FORK
    const std::string tmpDir = (fs::temp_directory_path() / ("rixof_fleet_" + std::to_string(::getpid()))).string();
    fs::create_directories(tmpDir);
    struct Running { pid_t pid; size_t idx; std::chrono::steady_clock::time_point start; };
    std::vector<Running> running;
    size_t next = 0;
    std::cout.flush();
    while (next < jobs.size() || !running.empty())
    {
        while (next < jobs.size() && static_cast<int>(running.size()) < maxPar)
        {
            const size_t idx = next++;
            const std::string out = tmpDir + "/job_" + std::to_string(idx) + ".txt";
            std::cout.flush();
            pid_t pid = ::fork();
            if (pid == 0)
            {
                JobResult r;
                r.name = jobs[idx].display;
                ExecuteJob(jobs[idx], r);
                WriteOutcomeFile(out, r, jobs[idx].scenario);
                std::_Exit(0);
            }
            running.push_back({pid, idx, std::chrono::steady_clock::now()});
        }
        // reap
        bool any = false;
        for (auto it = running.begin(); it != running.end();)
        {
            int st = 0;
            pid_t rp = ::waitpid(it->pid, &st, WNOHANG);
            const double el = std::chrono::duration<double>(std::chrono::steady_clock::now() - it->start).count();
            const Job& j = jobs[it->idx];
            if (rp == it->pid)
            {
                const std::string out = tmpDir + "/job_" + std::to_string(it->idx) + ".txt";
                if (WIFSIGNALED(st))
                    outcomes[it->idx] = CrashOutcome(j, "CRASH", std::string("process killed by signal ") + std::to_string(WTERMSIG(st)) + " (" + strsignal(WTERMSIG(st)) + ")");
                else if (!fs::exists(out))
                    outcomes[it->idx] = CrashOutcome(j, "CRASH", "no result written (exit code " + std::to_string(WEXITSTATUS(st)) + ")");
                else
                    outcomes[it->idx] = ReadOutcomeFile(out);
                outcomes[it->idx].scenario = j.scenario;
                outcomes[it->idx].display = j.display;
                std::cout << "[" << std::setw(3) << (it->idx + 1) << "/" << jobs.size() << "] " << std::setw(7) << outcomes[it->idx].status << "  "
                          << j.display << "  (" << Fmt(static_cast<float>(el), 1) << " s)\n";
                std::cout.flush();
                it = running.erase(it);
                any = true;
            }
            else if (el > timeoutS)
            {
                ::kill(it->pid, SIGKILL);
                ::waitpid(it->pid, &st, 0);
                outcomes[it->idx] = CrashOutcome(j, "TIMEOUT", "job exceeded " + std::to_string(timeoutS) + " s");
                outcomes[it->idx].scenario = j.scenario;
                outcomes[it->idx].display = j.display;
                std::cout << "[" << (it->idx + 1) << "/" << jobs.size() << "] TIMEOUT " << j.display << "\n";
                it = running.erase(it);
                any = true;
            }
            else ++it;
        }
        if (!any) ::usleep(20000);
    }
    std::error_code ec;
    fs::remove_all(tmpDir, ec);
#else
    for (size_t idx = 0; idx < jobs.size(); ++idx)
    {
        JobResult r;
        r.name = jobs[idx].display;
        ExecuteJob(jobs[idx], r);
        Outcome o;
        o.status = StatusOf(r);
        o.category = r.category;
        o.row = jobs[idx].scenario ? ScenarioRow(r) : VehicleRow(r);
        o.json = ToJson(r);
        o.details = Details(r);
        o.scenario = jobs[idx].scenario;
        o.display = jobs[idx].display;
        outcomes[idx] = o;
        std::cout << "[" << (idx + 1) << "/" << jobs.size() << "] " << o.status << "  " << jobs[idx].display << "\n";
    }
#endif

    // ---- report
    std::map<std::string, int> counts;
    int hardFails = 0;
    for (const auto& o : outcomes)
    {
        counts[o.status]++;
        if (o.status == "FAIL" || o.status == "CRASH") hardFails++;
    }

    std::ostringstream md;
    md << "# Rixof mod fleet report\n\n";
    md << "Generated by `test_mod_fleet` (source/android_port/tests/test_mod_fleet.cpp). Mods root: `" << modsDir << "`.\n\n";
    md << "Summary: " << jobs.size() << " jobs —";
    for (const auto& kv : counts) md << " " << kv.first << "=" << kv.second;
    md << "\n\nStatus legend: OK = no findings, WARN = functional issues (see details), FAIL = NaN/explosion/fall-through (hard test failure), "
          "CRASH = process crashed, NOLOAD = loader rejected file, TIMEOUT = job too slow.\n\n";
    md << "## Vehicles\n\n";
    md << "| vehicle [config] | category | status | nodes/beams/wheels | mass | rest height (min node, broken) | drive 5 s (FULL) | drive 5 s (LITE) | commands | hooks/ties/ropables/couplers |\n";
    md << "|---|---|---|---|---|---|---|---|---|---|\n";
    std::vector<size_t> order(outcomes.size());
    for (size_t i = 0; i < order.size(); ++i) order[i] = i;
    std::stable_sort(order.begin(), order.end(), [&](size_t a, size_t b) { return outcomes[a].category < outcomes[b].category; });
    for (size_t i : order) if (!outcomes[i].scenario) md << outcomes[i].row << "\n";
    md << "\n## Attachment / coupling scenarios\n\n";
    md << "| scenario | category | mode | status | outcome | lock state |\n|---|---|---|---|---|---|\n";
    for (size_t i : order) if (outcomes[i].scenario) md << outcomes[i].row << "\n";
    md << "\n## Details\n\n";
    for (size_t i : order) md << outcomes[i].details;

    std::ostringstream js;
    js << "{\"mods_dir\":" << JStr(modsDir) << ",\"jobs\":[";
    for (size_t i = 0; i < outcomes.size(); ++i) js << (i ? ",\n" : "\n") << (outcomes[i].json.empty() ? "{}" : outcomes[i].json);
    js << "\n]}\n";

    std::string reportBase = std::getenv("RIXOF_FLEET_REPORT") ? std::getenv("RIXOF_FLEET_REPORT") : (fs::path(modsDir) / "fleet-report").string();
    // Preserve a hand-written analysis section (everything after the marker) across re-runs.
    const std::string marker = "<!-- MANUAL ANALYSIS -->";
    std::string manual;
    {
        const std::string old = ReadFile(reportBase + ".md");
        const size_t pos = old.find(marker);
        if (pos != std::string::npos) manual = old.substr(pos);
    }
    {
        std::ofstream of(reportBase + ".md", std::ios::binary);
        of << md.str();
        if (!manual.empty()) of << "\n" << manual;
    }
    {
        std::ofstream of(reportBase + ".json", std::ios::binary);
        of << js.str();
    }

    // ---- console summary
    std::cout << "\n==== MOD FLEET SUMMARY ====\n";
    for (const auto& kv : counts) std::cout << "  " << kv.first << ": " << kv.second << "\n";
    for (size_t i : order)
        if (outcomes[i].status == "FAIL" || outcomes[i].status == "CRASH")
            std::cout << "  HARD FAILURE: " << outcomes[i].display << "\n";
    std::cout << "Report: " << reportBase << ".md / .json\n";
    if (hardFails > 0)
    {
        std::cout << "FAILED: " << hardFails << " job(s) crashed / produced NaN / exploded\n";
        return 1;
    }
    std::cout << "PASSED (warnings are informational)\n";
    return 0;
}
