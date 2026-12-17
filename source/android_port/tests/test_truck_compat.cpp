// Truck-file compatibility layer tests: section configs, comment blocks, inertia,
// collision boxes, command metadata and the loader compatibility report.
//
// Usage:
//   test_truck_compat                         run all tests (real mods are optional)
//   test_truck_compat --dump <file> [config]  print the report of one truck file
//
// Real mod directories (never committed) are taken from RIXOF_TEST_MODS_DIR or the
// compiled-in default; missing directories are skipped, not failed.

#include "RoRActor.h"
#include "RoRTruckCompat.h"
#include "RoRWorld.h"

#include <algorithm>
#include <chrono>
#include <cstring>
#include <cmath>
#include <cstdlib>
#include <dirent.h>
#include <fstream>
#include <iostream>
#include <sstream>
#include <string>
#include <sys/stat.h>
#include <vector>

using namespace Ogre;
using namespace RoR;

static int g_failures = 0;
static int g_checks = 0;
#define CHECK(cond)                                                                      \
    do {                                                                                 \
        ++g_checks;                                                                      \
        if (!(cond)) {                                                                   \
            ++g_failures;                                                                \
            std::cerr << "CHECK FAILED " << __FILE__ << ":" << __LINE__ << ": " #cond "\n"; \
        }                                                                                \
    } while (0)

static std::string ReadFile(const std::string& path)
{
    std::ifstream ifs(path, std::ios::binary);
    if (!ifs.is_open()) return "";
    std::ostringstream oss;
    oss << ifs.rdbuf();
    return oss.str();
}

static bool IsDir(const std::string& p)
{
    struct stat st;
    return stat(p.c_str(), &st) == 0 && S_ISDIR(st.st_mode);
}

static std::vector<std::string> ListTruckFiles(const std::string& dir)
{
    static const char* kExt[] = {".truck", ".trailer", ".load", ".car", ".boat", ".airplane", ".fixed", ".machine", ".train"};
    std::vector<std::string> out;
    DIR* d = opendir(dir.c_str());
    if (!d) return out;
    while (dirent* e = readdir(d))
    {
        std::string n = e->d_name;
        if (n == "." || n == "..") continue;
        const std::string full = dir + "/" + n;
        if (IsDir(full))
        {
            auto sub = ListTruckFiles(full);
            out.insert(out.end(), sub.begin(), sub.end());
            continue;
        }
        std::string low = n;
        for (char& c : low) c = static_cast<char>(std::tolower(static_cast<unsigned char>(c)));
        for (const char* ext : kExt)
        {
            const size_t el = std::strlen(ext);
            if (low.size() > el && low.compare(low.size() - el, el, ext) == 0) { out.push_back(full); break; }
        }
    }
    closedir(d);
    std::sort(out.begin(), out.end());
    return out;
}

static std::string g_inertiaCfg;
static std::string g_torqueCfg;

static bool LoadActor(Actor& a, const std::string& text, const std::string& name, const std::string& cfg = "")
{
    return a.LoadFromTruckText(text, name, Vector3(0, 2, 0), Quaternion::IDENTITY, g_torqueCfg, g_inertiaCfg, cfg);
}

static void DumpReport(const Actor& a)
{
    const auto& r = a.ar_compat;
    std::cout << "name: " << r.name << "\nconfigs:";
    for (const auto& c : r.configs) std::cout << " [" << c << "]";
    std::cout << "\nactive_config: " << r.activeConfig << "  default_skin: " << r.defaultSkin
              << "  orphan_lines: " << r.orphanLines << "  excluded_lines: " << r.excludedSectionLines << "\n";
    for (const auto& e : r.keywords)
        std::cout << "  " << e.keyword << " count=" << e.count << " entries=" << e.entries << " status="
                  << CompatStatusName(e.status) << (e.note.empty() ? "" : " note=" + e.note) << "\n";
    for (const auto& c : BuildCompatCategories(r))
        std::cout << "  [cat] " << c.id << " = " << c.status << (c.details.empty() ? "" : " :: " + c.details) << "\n";
    std::cout << "  stats:";
    for (const auto& s : BuildCompatStats(a)) std::cout << " " << s.first << "=" << s.second;
    std::cout << "\n  commands:\n";
    for (const auto& cp : a.ar_command_pairs)
        std::cout << "    " << cp.shortKey << "/" << cp.longKey << " " << (cp.isRotator ? "rotator" : "command")
                  << " motion=" << cp.motion << " group=" << cp.group << " len=[" << cp.lengthMin << "," << cp.lengthMax
                  << "] beams=" << cp.beamIndices.size() << " raw='" << cp.rawDescription << "' label='" << cp.description << "'\n";
}

// ---------------------------------------------------------------------------
// Inline fixtures
// ---------------------------------------------------------------------------

static const char* kConfigTruck = R"(Section Config Test
fileinfo -1, 0, 1
comment
nodes
this text must never be parsed 9, 9, 9
beams
1, 2
end_comment
description
nodes and beams in a description must be ignored too
end_description
sectionconfig 0 Short
sectionconfig 0 Long
globals
500, 0, tracks/beam
nodes
1, 0, 0, 0
2, 1, 0, 0
3, 0, 1, 0
section 0 Long
4, 0, 0, 1
5, 1, 0, 1
end_section
section 0 Short Long
6, 0.5, 1, 0
end_section
beams
1, 2
1, 3
2, 3
section 0 Long
4, 5
1, 4
2, 5
end_section
3, 6
nodecollision
1, 0.2
2, 0.2
rigidifiers
1, 2, 3
hookgroup 1 2 3
forvert 1 2 3 verts: 0-3
default_skin Red_Paint
cameras
1, 2, 3
end
)";

static void TestSectionConfigs()
{
    const std::string text = kConfigTruck;
    auto cfgs = GetTruckSectionConfigs(text);
    CHECK(cfgs.size() == 2);
    CHECK(cfgs.size() == 2 && cfgs[0] == "Short" && cfgs[1] == "Long");

    Actor shortA, longA, defA, badA;
    CHECK(LoadActor(shortA, text, "cfg.truck", "Short"));
    CHECK(LoadActor(longA, text, "cfg.truck", "Long"));
    CHECK(LoadActor(defA, text, "cfg.truck", ""));
    CHECK(LoadActor(badA, text, "cfg.truck", "DoesNotExist"));

    // Short: nodes 1,2,3,6 ; Long: 1..6
    CHECK(shortA.ar_num_nodes == 4);
    CHECK(longA.ar_num_nodes == 6);
    CHECK(shortA.ar_num_beams == 4);  // 1-2 1-3 2-3 3-6
    CHECK(longA.ar_num_beams == 7);   // + 4-5 1-4 2-5
    CHECK(defA.ar_num_nodes == 4);    // default = first declared
    CHECK(defA.ar_section_config == "Short");
    CHECK(badA.ar_num_nodes == 4 && !badA.ar_compat.requestedConfigFound);
    CHECK(longA.ar_section_config == "Long");
    CHECK(longA.ar_compat.activeConfig == "Long");

    // Comment / description bodies never reach the parser; obsolete blocks do not leak lines into `beams`
    const auto* nc = longA.ar_compat.Find("nodecollision");
    CHECK(nc && nc->count == 1 && nc->entries == 2 && nc->status == CompatStatus::Informational);
    const auto* rg = longA.ar_compat.Find("rigidifiers");
    CHECK(rg && rg->entries == 1);
    const auto* cm = longA.ar_compat.Find("comment");
    CHECK(cm && cm->count == 1);
    CHECK(longA.ar_compat.commentBlocks == 1);
    const auto* fv = longA.ar_compat.Find("forvert");
    CHECK(fv && fv->status == CompatStatus::Skipped);
    CHECK(longA.ar_compat.defaultSkin == "Red Paint");
    const auto* bm = longA.ar_compat.Find("beams");
    CHECK(bm && bm->entries == 7);
    const auto* sec = shortA.ar_compat.Find("section");
    CHECK(sec && sec->count == 3);
    CHECK(shortA.ar_compat.excludedSectionLines == 5);
    // `cameras` after the obsolete blocks still parsed
    CHECK(longA.ar_num_cameras == 1);
    std::cout << "  section configs: Short nodes=" << shortA.ar_num_nodes << " Long nodes=" << longA.ar_num_nodes << "\n";
}

static const char* kInertiaTruck = R"(Inertia Test
globals
2000, 0, tracks/beam
nodes
1, 0, 0, 0
2, 2, 0, 0
3, 0, 2, 0
4, 0, 0, 2
5, 0, 3, 0
6, 0, 0, 3
beams
1, 2
1, 3
1, 4
2, 3
2, 4
3, 4
set_inertia_defaults 1.0, 1.0, linear linear
commands2
3, 5, 0.5, 0.5, 0.5, 1.5, 1, 2, n, Boom_Lift
set_inertia_defaults -1
commands2
4, 6, 0.5, 0.5, 0.5, 1.5, 3, 4, n, Slide
1, 6, 0.5, 0.5, 0.5, 1.5, 5, 6, n, Custom, 2.0, 2.0, myinertia, myinertia
hydros
2, 5, 0.1, s, 0.5, 0.5, linear, linear
beams
1, 5
2, 6
collisionboxes
1, 2, 3
4, 6
cameras
1, 2, 3
end
)";

static void TestInertiaAndMetadata()
{
    Actor a;
    CHECK(LoadActor(a, kInertiaTruck, "inertia.truck"));
    // Defaults applied to keys 1/2, reset before 3/4, explicit (custom -> linear fallback) on 5/6
    CHECK(a.ar_command_key[1].command_inertia.IsActive());
    CHECK(a.ar_command_key[2].command_inertia.IsActive());
    CHECK(!a.ar_command_key[3].command_inertia.IsActive());
    CHECK(!a.ar_command_key[4].command_inertia.IsActive());
    CHECK(a.ar_command_key[5].command_inertia.IsActive());
    CHECK(!a.ar_hydros.empty() && a.ar_hydros[0].hb_inertia.IsActive());
    CHECK(a.ar_compat.inertiaFunctionsMissing.size() == 1);
    const auto* c2 = a.ar_compat.Find("commands2");
    CHECK(c2 && c2->status == CompatStatus::Partial);

    // Linear ramp: start_delay 1.0 -> output rises over ~1s, monotonic, reaches the input
    CmdKeyInertia ramp = a.ar_command_key[1].command_inertia;
    float prev = 0.f, at100ms = 0.f;
    bool monotonic = true;
    for (int i = 1; i <= 4000; ++i)
    {
        float v = ramp.CalcCmdKeyDelay(1.0f, 0.0005f);
        if (v + 1e-6f < prev) monotonic = false;
        prev = v;
        if (i == 200) at100ms = v;
    }
    CHECK(monotonic);
    CHECK(at100ms > 0.0f && at100ms < 0.5f);
    CHECK(std::fabs(prev - 1.0f) < 5e-3f);
    std::cout << "  inertia ramp: 0.1s=" << at100ms << " 2.0s=" << prev << "\n";

    // Command metadata: key1/2 beam 3->5 is vertical (y), key 3/4 beam 4->6 lies on z
    const Actor::CommandPairInfo* lift = nullptr;
    const Actor::CommandPairInfo* slide = nullptr;
    for (const auto& cp : a.ar_command_pairs)
    {
        if (cp.shortKey == 1) lift = &cp;
        if (cp.shortKey == 3) slide = &cp;
    }
    CHECK(lift && lift->motion == "vertical");
    CHECK(lift && lift->rawDescription == "Boom_Lift");
    CHECK(lift && std::fabs(lift->lengthMin - 0.5f) < 1e-3f && std::fabs(lift->lengthMax - 1.5f) < 1e-3f);
    CHECK(slide && slide->motion != "vertical" && slide->motion != "mixed");
    CHECK(lift && slide && lift->group != slide->group);
    std::cout << "  metadata: lift=" << (lift ? lift->motion : "?") << " slide=" << (slide ? slide->motion : "?") << "\n";

    // collisionboxes: 2 boxes, upstream culling helper works between actors
    CHECK(a.ar_collision_box_nodes.size() == 2);
    CHECK(a.ar_collision_box_nodes.size() == 2 && a.ar_collision_box_nodes[0].size() == 3);
    Actor b;
    CHECK(LoadActor(b, kInertiaTruck, "inertia.truck"));
    b.ResetPosition(Vector3(0.05f, 2, 0.05f), Quaternion::IDENTITY);
    a.UpdateBoundingBoxes();
    b.UpdateBoundingBoxes();
    CHECK(Actor::CheckCollAabbIntersect(a, b));
    // Whole-actor AABBs overlap but no collision box pair does -> culled like upstream
    b.ResetPosition(Vector3(0.6f, 2, 0.6f), Quaternion::IDENTITY);
    b.UpdateBoundingBoxes();
    CHECK(a.ar_bounding_box.intersects(b.ar_bounding_box));
    CHECK(!Actor::CheckCollAabbIntersect(a, b));
    b.ResetPosition(Vector3(50, 2, 0), Quaternion::IDENTITY);
    b.UpdateBoundingBoxes();
    CHECK(!Actor::CheckCollAabbIntersect(a, b));
    const auto* cb = a.ar_compat.Find("collisionboxes");
    CHECK(cb && cb->status == CompatStatus::Supported && cb->entries == 2);
}

static void TestBlockKeywordsDoNotSwallow()
{
    // Unsupported block keywords must consume their own lines and nothing else
    const std::string text = R"(Swallow Test
nodes
1, 0, 0, 0
2, 1, 0, 0
3, 0, 1, 0
scripts
myscript.as
customdashboardinputs
foo, bar
assetpacks
pack.assetpack
flaregroups_no_import
1
turboprops2
1, 2, 3, 3, 3, 3, 1, 1, 1, 1
screwprops
1, 2, 3, 500
beams
1, 2
2, 3
3, 1
speedlimiter 50
set_skeleton_settings 1 1
slopebrake 1 2 3
4, 1, 1, 1
)";
    Actor a;
    CHECK(LoadActor(a, text, "swallow.truck"));
    CHECK(a.ar_num_nodes == 3);
    CHECK(a.ar_num_beams == 3);
    const auto* sc = a.ar_compat.Find("scripts");
    CHECK(sc && sc->status == CompatStatus::Skipped && sc->entries == 1);
    const auto* tp = a.ar_compat.Find("turboprops2");
    CHECK(tp && tp->entries == 1 && tp->status == CompatStatus::Skipped);
    bool aeroMissing = false;
    for (const auto& c : BuildCompatCategories(a.ar_compat))
        if (c.id == "aero" && c.status == "missing") aeroMissing = true;
    CHECK(aeroMissing);
    const auto* bm = a.ar_compat.Find("beams");
    CHECK(bm && bm->entries == 4); // includes the bogus "4, 1, 1, 1" line after directives (still in beams block)
    auto cats = BuildCompatCategories(a.ar_compat);
    bool scriptsMissing = false;
    for (const auto& c : cats)
        if (c.id == "scripts" && c.status == "missing") scriptsMissing = true;
    CHECK(scriptsMissing);
}

// ---------------------------------------------------------------------------
// Real mods (optional)
// ---------------------------------------------------------------------------

static std::string ModsRoot()
{
    if (const char* env = std::getenv("RIXOF_TEST_MODS_DIR")) return env;
#ifdef ROR_DEFAULT_TEST_MODS_DIR
    return ROR_DEFAULT_TEST_MODS_DIR;
#else
    return "";
#endif
}

static void TestRealMods()
{
    const std::string root = ModsRoot();
    if (root.empty() || !IsDir(root))
    {
        std::cout << "  SKIP real mods (no test-mods directory)\n";
        return;
    }

    // Terex RT 130 crane
    const std::string terex = root + "/hub/terex-rt-130/Terex-RT-130.truck";
    if (IsDir(root + "/hub/terex-rt-130"))
    {
        Actor a;
        CHECK(LoadActor(a, ReadFile(terex), "Terex-RT-130.truck"));
        DumpReport(a);
        const auto* si = a.ar_compat.Find("set_inertia_defaults");
        CHECK(si && si->count >= 2);
        CHECK(a.ar_command_key[1].command_inertia.IsActive() || a.ar_command_key[2].command_inertia.IsActive() ||
              a.ar_command_key[3].command_inertia.IsActive());
        CHECK(!a.ar_command_pairs.empty());
        bool anyEvent = false;
        for (const auto& anims : a.ar_prop_anims)
            for (const auto& an : anims)
                if (an.source == "event" && an.eventCmdKey > 0) anyEvent = true;
        CHECK(anyEvent);
    }
    else std::cout << "  SKIP terex-rt-130\n";

    // Komatsu PC450 (configs Clean/Dirty)
    const std::string kdir = root + "/hub/komatsu-pc450lc8-grapple-poli";
    if (IsDir(kdir))
    {
        const std::string text = ReadFile(kdir + "/Komatsu-PC450LC-8.truck");
        auto cfgs = GetTruckSectionConfigs(text);
        CHECK(cfgs.size() == 2);
        Actor a;
        CHECK(LoadActor(a, text, "Komatsu-PC450LC-8.truck"));
        DumpReport(a);
        CHECK(a.ar_section_config == "komatsu_Clean");
        CHECK(!a.ar_managed_materials.empty());
        CHECK(a.ar_compat.Find("section") != nullptr);
        Actor d;
        CHECK(LoadActor(d, text, "Komatsu-PC450LC-8.truck", "komatsu_Dirty"));
        CHECK(d.ar_section_config == "komatsu_Dirty");
        // Different textures, same structure
        CHECK(d.ar_num_nodes == a.ar_num_nodes);
        bool texDiffers = false;
        for (size_t i = 0; i < std::min(a.ar_managed_materials.size(), d.ar_managed_materials.size()); ++i)
            if (a.ar_managed_materials[i].tex1 != d.ar_managed_materials[i].tex1) texDiffers = true;
        CHECK(texDiffers);
    }
    else std::cout << "  SKIP komatsu-pc450\n";

    // ETK I-series (section names without sectionconfig)
    const std::string edir = root + "/etk-i-series";
    if (IsDir(edir))
    {
        for (const auto& f : ListTruckFiles(edir))
        {
            if (f.find("etkischwerin.truck") == std::string::npos) continue;
            const std::string text = ReadFile(f);
            auto cfgs = GetTruckSectionConfigs(text);
            CHECK(cfgs.size() == 2);
            Actor a;
            CHECK(LoadActor(a, text, "etkischwerin.truck"));
            DumpReport(a);
            CHECK(a.ar_section_config == "Blue");
        }
    }
    else std::cout << "  SKIP etk-i-series\n";

    // Every hub / etk mod file, every config: must load without crash
    int files = 0, loads = 0, failed = 0;
    double worstMs = 0.0;
    std::string worstFile;
    for (const std::string& sub : {root + "/hub", root + "/etk-i-series"})
    {
        if (!IsDir(sub)) continue;
        for (const auto& f : ListTruckFiles(sub))
        {
            const std::string text = ReadFile(f);
            if (text.empty()) continue;
            files++;
            auto cfgs = GetTruckSectionConfigs(text);
            if (cfgs.empty()) cfgs.push_back("");
            for (const auto& c : cfgs)
            {
                const auto t0 = std::chrono::steady_clock::now();
                Actor a;
                const bool ok = LoadActor(a, text, f.substr(f.find_last_of('/') + 1), c);
                const double ms = std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - t0).count();
                if (ms > worstMs) { worstMs = ms; worstFile = f + " [" + c + "]"; }
                loads++;
                if (!ok || a.ar_num_nodes <= 0 || a.ar_section_config != c)
                {
                    failed++;
                    std::cerr << "  LOAD FAILED: " << f << " config='" << c << "'\n";
                }
            }
        }
    }
    CHECK(failed == 0);
    std::cout << "  real mods: " << files << " files, " << loads << " config loads, " << failed
              << " failed, slowest " << worstMs << " ms (" << worstFile << ")\n";
}

int main(int argc, char** argv)
{
#ifdef ROR_ASSETS_DIR
    g_inertiaCfg = ReadFile(std::string(ROR_ASSETS_DIR) + "/config/inertia_models.cfg");
    g_torqueCfg = ReadFile(std::string(ROR_ASSETS_DIR) + "/config/torque_models.cfg");
#endif
    if (argc >= 3 && std::string(argv[1]) == "--dump")
    {
        Actor a;
        const bool ok = LoadActor(a, ReadFile(argv[2]), argv[2], argc >= 4 ? argv[3] : "");
        std::cout << "load: " << (ok ? "ok" : "FAILED") << "\n";
        DumpReport(a);
        return ok ? 0 : 1;
    }

    std::cout << "[test_truck_compat]\n";
    TestSectionConfigs();
    TestInertiaAndMetadata();
    TestBlockKeywordsDoNotSwallow();
    TestRealMods();
    std::cout << "RESULT: " << (g_checks - g_failures) << "/" << g_checks << " checks passed\n";
    return g_failures == 0 ? 0 : 1;
}
