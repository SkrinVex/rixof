/*
    This source file is part of Rixof (Rigs of Rods port).

    Rigs of Rods is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License version 3, as
    published by the Free Software Foundation.
*/

#include "RoRTruckCompat.h"
#include "RoRActor.h"

#include <algorithm>
#include <cctype>
#include <cmath>
#include <cstring>
#include <functional>
#include <sstream>
#include <unordered_map>

namespace RoR {

namespace {

using S = CompatStatus;
using K = TruckKwKind;

// Single source of truth for keyword handling & default support status.
const TruckKeywordInfo kKeywords[] = {
    // ---- meta / file info
    {"author",                       K::Directive, S::Informational, "",           "Author metadata"},
    {"fileinfo",                     K::Directive, S::Informational, "",           "File metadata"},
    {"fileformatversion",            K::Directive, S::Informational, "",           "File format version"},
    {"guid",                         K::Directive, S::Informational, "",           "Vehicle GUID"},
    {"description",                  K::Block,     S::Informational, "",           "Description text (shown in menus only)"},
    {"end_description",              K::Directive, S::Informational, "",           ""},
    {"help",                         K::Block,     S::Informational, "",           "Help panel material is not shown"},
    {"comment",                      K::Directive,     S::Informational, "",           "Comment block skipped"},
    {"end_comment",                  K::Directive, S::Informational, "",           ""},
    {"sectionconfig",                K::Directive, S::Supported,     "",           "Section configuration declared"},
    {"section",                      K::Directive, S::Supported,     "",           "Config-dependent block"},
    {"end_section",                  K::Directive, S::Supported,     "",           ""},
    {"end",                          K::Directive, S::Informational, "",           ""},
    {"assetpacks",                   K::Block,     S::Informational, "",           "Asset pack dependencies are not loaded automatically; resources must be inside the mod"},
    {"default_skin",                 K::Directive, S::Informational, "materials",  "Default skin name recorded; .skin files are not applied"},
    {"rollon",                       K::Directive, S::Informational, "",           "Roll-on/roll-off flag (no effect in Rixof)"},
    {"rescuer",                      K::Directive, S::Informational, "",           "Rescue vehicle flag (no effect in Rixof)"},
    {"hideinchooser",                K::Directive, S::Informational, "",           ""},
    {"set_shadows",                  K::Directive, S::Informational, "",           "Shadow mode hint ignored"},
    {"set_skeleton_settings",        K::Directive, S::Informational, "",           "Skeleton view settings ignored"},
    {"guisettings",                  K::Block,     S::Informational, "interior",   "Dashboard GUI settings ignored; Rixof HUD is used"},
    {"extcamera",                    K::Directive, S::Skipped,       "interior",   "External camera mode ignored; default orbit camera is used"},

    // ---- physics
    {"globals",                      K::Block,     S::Supported,     "physics",    ""},
    {"nodes",                        K::Block,     S::Supported,     "physics",    ""},
    {"nodes2",                       K::Block,     S::Supported,     "physics",    ""},
    {"beams",                        K::Block,     S::Supported,     "physics",    ""},
    {"minimass",                     K::Block,     S::Supported,     "physics",    ""},
    {"set_default_minimass",         K::Directive, S::Supported,     "physics",    ""},
    {"set_beam_defaults",            K::Directive, S::Supported,     "physics",    ""},
    {"set_beam_defaults_scale",      K::Directive, S::Supported,     "physics",    ""},
    {"set_node_defaults",            K::Directive, S::Supported,     "physics",    ""},
    {"enable_advanced_deformation",  K::Directive, S::Supported,     "physics",    ""},
    {"detacher_group",               K::Directive, S::Supported,     "physics",    ""},
    {"contacters",                   K::Block,     S::Supported,     "physics",    ""},
    {"fixes",                        K::Block,     S::Supported,     "physics",    ""},
    {"set_collision_range",          K::Directive, S::Supported,     "physics",    ""},
    {"submesh_groundmodel",          K::Directive, S::Supported,     "physics",    ""},
    {"collisionboxes",               K::Block,     S::Supported,     "physics",    "Per-box AABB culling for actor-actor collisions (upstream semantics)"},
    {"nodecollision",                K::Block,     S::Informational, "physics",    "Obsolete; ignored by upstream RoR too"},
    {"rigidifiers",                  K::Block,     S::Informational, "physics",    "Obsolete; ignored by upstream RoR too"},
    {"wheels",                       K::Block,     S::Supported,     "physics",    ""},
    {"wheels2",                      K::Block,     S::Supported,     "physics",    ""},
    {"wheeldetachers",               K::Block,     S::Supported,     "physics",    ""},
    {"fusedrag",                     K::Block,     S::Supported,     "physics",    ""},
    {"position_nodes",               K::Block,     S::Skipped,       "physics",    "Non-standard keyword ignored"},

    // ---- geometry
    {"submesh",                      K::Directive, S::Supported,     "geometry",   ""},
    {"texcoords",                    K::Block,     S::Supported,     "geometry",   ""},
    {"cab",                          K::Block,     S::Supported,     "geometry",   ""},
    {"backmesh",                     K::Directive, S::Supported,     "geometry",   ""},
    {"flexbodies",                   K::Block,     S::Supported,     "geometry",   ""},
    {"forset",                       K::Directive, S::Supported,     "geometry",   ""},
    {"forvert",                      K::Directive, S::Skipped,       "geometry",   "Explicit vertex-to-node bindings not implemented; automatic flexbody binding is used"},
    {"flexbody_camera_mode",         K::Directive, S::Supported,     "geometry",   ""},
    {"meshwheels",                   K::Block,     S::Supported,     "geometry",   ""},
    {"meshwheels2",                  K::Block,     S::Supported,     "geometry",   ""},
    {"flexbodywheels",               K::Block,     S::Supported,     "geometry",   ""},
    {"meshwheels_config",            K::Block,     S::Skipped,       "geometry",   "Non-standard keyword ignored"},

    // ---- engine / drivetrain
    {"engine",                       K::Block,     S::Supported,     "engine",     ""},
    {"engoption",                    K::Block,     S::Supported,     "engine",     ""},
    {"engturbo",                     K::Block,     S::Supported,     "engine",     ""},
    {"torquecurve",                  K::Block,     S::Supported,     "engine",     ""},
    {"brakes",                       K::Block,     S::Supported,     "engine",     ""},
    {"antilockbrakes",               K::Directive, S::Supported,     "engine",     ""},
    {"anti_lock_brakes",             K::Directive, S::Supported,     "engine",     ""},
    {"tractioncontrol",              K::Directive, S::Supported,     "engine",     ""},
    {"traction_control",             K::Directive, S::Supported,     "engine",     ""},
    {"cruisecontrol",                K::Directive, S::Supported,     "engine",     ""},
    {"speedlimiter",                 K::Directive, S::Supported,     "engine",     ""},
    {"slopebrake",                   K::Directive, S::Informational, "engine",     "Parsed but has no effect in Rigs of Rods either"},
    {"transfercase",                 K::Block,     S::Supported,     "engine",     ""},
    {"interaxles",                   K::Block,     S::Supported,     "engine",     ""},
    {"speedomax",                    K::Directive, S::Supported,     "interior",   ""},

    // ---- suspension
    {"shocks",                       K::Block,     S::Supported,     "suspension", ""},
    {"shocks2",                      K::Block,     S::Supported,     "suspension", ""},
    {"shocks3",                      K::Block,     S::Supported,     "suspension", ""},
    {"axles",                        K::Block,     S::Supported,     "suspension", ""},

    // ---- materials
    {"managedmaterials",             K::Block,     S::Supported,     "materials",  ""},
    {"set_managedmaterials_options", K::Directive, S::Informational, "materials",  "Double-sided option ignored"},
    {"materialflarebindings",        K::Block,     S::Supported,     "materials",  ""},
    {"envmap",                       K::Directive, S::Informational, "materials",  "Obsolete; ignored by upstream RoR too"},

    // ---- interior / cameras
    {"props",                        K::Block,     S::Supported,     "interior",   ""},
    {"prop_camera_mode",             K::Directive, S::Supported,     "interior",   ""},
    {"airbags",                      K::Block,     S::Supported,     "interior",   ""},
    {"occupants",                    K::Block,     S::Supported,     "interior",   ""},
    {"cinecam",                      K::Block,     S::Supported,     "interior",   ""},
    {"cameras",                      K::Block,     S::Supported,     "interior",   ""},
    {"camerarail",                   K::Block,     S::Supported,     "interior",   ""},
    {"camerarails",                  K::Block,     S::Supported,     "interior",   ""},
    {"videocamera",                  K::Block,     S::Supported,     "interior",   ""},
    {"customdashboardinputs",        K::Block,     S::Partial,       "interior",   "Inputs are registered ('d' flares can use them); values are only set by vehicle scripts"},

    // ---- animations
    {"animators",                    K::Block,     S::Supported,     "animations", ""},
    {"add_animation",                K::Directive, S::Supported,     "animations", ""},

    // ---- mechanisms
    {"commands",                     K::Block,     S::Supported,     "mechanisms", ""},
    {"commands2",                    K::Block,     S::Supported,     "mechanisms", ""},
    {"hydros",                       K::Block,     S::Supported,     "mechanisms", ""},
    {"rotators",                     K::Block,     S::Supported,     "mechanisms", ""},
    {"rotators2",                    K::Block,     S::Supported,     "mechanisms", ""},
    {"set_inertia_defaults",         K::Directive, S::Supported,     "mechanisms", ""},
    {"ties",                         K::Block,     S::Supported,     "mechanisms", ""},
    {"ropes",                        K::Block,     S::Supported,     "mechanisms", ""},
    {"ropables",                     K::Block,     S::Supported,     "mechanisms", ""},
    {"hooks",                        K::Block,     S::Supported,     "mechanisms", ""},
    {"hookgroup",                    K::Directive, S::Informational, "mechanisms", "Obsolete; ignored by upstream RoR too"},
    {"slidenodes",                   K::Block,     S::Supported,     "mechanisms", ""},
    {"slidenode_connect_instantly",  K::Directive, S::Supported,     "mechanisms", "Rixof slidenodes are always attached at spawn"},
    {"railgroups",                   K::Block,     S::Supported,     "mechanisms", ""},
    {"lockgroups",                   K::Block,     S::Supported,     "mechanisms", ""},
    {"lockgroup_default_nolock",     K::Directive, S::Supported,     "mechanisms", ""},
    {"triggers",                     K::Block,     S::Supported,     "mechanisms", ""},
    {"forwardcommands",              K::Directive, S::Supported,     "mechanisms", ""},
    {"importcommands",               K::Directive, S::Supported,     "mechanisms", ""},

    // ---- lights
    {"flares",                       K::Block,     S::Supported,     "lights",     ""},
    {"flares2",                      K::Block,     S::Supported,     "lights",     ""},
    {"flares3",                      K::Block,     S::Supported,     "lights",     ""},
    {"flaregroups_no_import",        K::Block,     S::Informational, "lights",     "Flare import filter ignored (all flares are imported)"},

    // ---- effects (not categorised)
    {"exhausts",                     K::Block,     S::Supported,     "",           ""},
    {"particles",                    K::Block,     S::Supported,     "",           ""},
    {"custom_particles",             K::Block,     S::Skipped,       "",           "Non-standard keyword ignored"},

    // ---- sounds
    {"soundsources",                 K::Block,     S::Supported,     "sounds",     ""},
    {"soundsources2",                K::Block,     S::Supported,     "sounds",     ""},
    {"disabledefaultsounds",         K::Directive, S::Informational, "sounds",     "Default sounds flag recorded"},

    // ---- aero (aircraft physics not implemented: consumed and skipped)
    {"wings",                        K::Block,     S::Skipped,       "aero",       "Aerodynamic wings not implemented"},
    {"airbrakes",                    K::Block,     S::Skipped,       "aero",       "Airbrakes not implemented"},
    {"turboprops",                   K::Block,     S::Skipped,       "aero",       "Turboprop engines not implemented"},
    {"turboprops2",                  K::Block,     S::Skipped,       "aero",       "Turboprop engines not implemented"},
    {"turbojets",                    K::Block,     S::Skipped,       "aero",       "Turbojet engines not implemented"},
    {"pistonprops",                  K::Block,     S::Skipped,       "aero",       "Piston-prop engines not implemented"},

    // ---- marine
    {"screwprops",                   K::Block,     S::Skipped,       "marine",     "Boat propellers not implemented"},

    // ---- scripts
    {"scripts",                      K::Block,     S::Skipped,       "scripts",    "AngelScript vehicle scripts are not supported"},
};

std::string LowerFirstToken(const std::string& line)
{
    size_t b = 0;
    while (b < line.size() && (line[b] == ' ' || line[b] == '\t')) ++b;
    size_t e = b;
    while (e < line.size() && line[e] != ' ' && line[e] != '\t' && line[e] != ',' && line[e] != '\r') ++e;
    std::string t = line.substr(b, e - b);
    for (char& c : t) c = static_cast<char>(std::tolower(static_cast<unsigned char>(c)));
    return t;
}

std::vector<std::string> SplitWs(const std::string& s)
{
    std::vector<std::string> out;
    std::string cur;
    for (char c : s)
    {
        if (c == ' ' || c == '\t' || c == ',' || c == '\r')
        {
            if (!cur.empty()) { out.push_back(cur); cur.clear(); }
        }
        else cur.push_back(c);
    }
    if (!cur.empty()) out.push_back(cur);
    return out;
}

// Strip ';' and '//' comments; returns trimmed content.
std::string StripComment(const std::string& raw)
{
    std::string s = raw;
    size_t sc = s.find(';');
    if (sc != std::string::npos) s.resize(sc);
    size_t sl = s.find("//");
    if (sl != std::string::npos) s.resize(sl);
    size_t b = s.find_first_not_of(" \t\r");
    if (b == std::string::npos) return "";
    size_t e = s.find_last_not_of(" \t\r");
    return s.substr(b, e - b + 1);
}

} // namespace

const char* CompatStatusName(CompatStatus s)
{
    switch (s)
    {
    case CompatStatus::Supported: return "supported";
    case CompatStatus::Partial: return "partial";
    case CompatStatus::Skipped: return "skipped";
    case CompatStatus::Informational: return "informational";
    }
    return "supported";
}

const TruckKeywordInfo* FindTruckKeyword(const std::string& lowerTok)
{
    static const std::map<std::string, const TruckKeywordInfo*> table = [] {
        std::map<std::string, const TruckKeywordInfo*> m;
        for (const auto& k : kKeywords) m[k.name] = &k;
        return m;
    }();
    auto it = table.find(lowerTok);
    return it == table.end() ? nullptr : it->second;
}

bool IsPropAnimSourceSupported(const std::string& s)
{
    // Must match the evaluator in RoRSimulationNode (prop animation update).
    static const char* kSupported[] = {
        "permanent", "steeringwheel", "speedo", "tacho", "accel", "brakes", "parking", "clutch",
        "shifterman1", "shifterman2", "shifterlin", "autoshifterlin", "sequential", "signalstalk", "ignition",
        "event", "gearreverse", "gearneutral", "heading", "roll", "pitch", "difflock",
        // Rixof extras (non-upstream aliases)
        "steering", "throttle", "brake", "fuel", "temp", "coolant", "shifterauto", "shifterseq", "blinker",
    };
    for (const char* k : kSupported)
        if (s == k) return true;
    return false;
}

bool IsUpstreamPropAnimSource(const std::string& s)
{
    static const char* kUpstream[] = {
        "airspeed", "vvi", "altimeter100k", "altimeter10k", "altimeter1k", "aoa", "flap", "airbrake", "roll",
        "pitch", "brakes", "accel", "clutch", "speedo", "tacho", "turbo", "parking", "shifterman1", "shifterman2",
        "sequential", "shifterlin", "autoshifterlin", "torque", "heading", "difflock", "rudderboat", "throttleboat",
        "steeringwheel", "aileron", "elevator", "rudderair", "permanent", "event", "dashboard", "signalstalk",
        "gearreverse", "gearneutral", "ignition",
    };
    for (const char* k : kUpstream)
        if (s == k) return true;
    // numbered aero sources: throttleN, rpmN, aerotorqN, aeropitN, aerostatusN
    for (const char* p : {"throttle", "rpm", "aerotorq", "aeropit", "aerostatus"})
    {
        const size_t n = std::strlen(p);
        if (s.size() > n && s.compare(0, n, p) == 0 && std::isdigit(static_cast<unsigned char>(s[n])))
            return true;
    }
    return false;
}

// ---------------------------------------------------------------------------

TruckPreprocessResult PreprocessTruckText(const std::string& text, const std::string& requestedConfig)
{
    TruckPreprocessResult res;

    std::vector<std::string> lines;
    {
        std::istringstream iss(text);
        std::string l;
        while (std::getline(iss, l)) lines.push_back(l);
    }

    // Title line index: first line, unless it is blank or a comment (loader rule).
    auto isTitle = [&](size_t i) {
        if (i != 0) return false;
        std::string t = StripComment(lines[0]);
        size_t b = lines[0].find_first_not_of(" \t\r");
        return !t.empty() && b != std::string::npos && lines[0][b] != ';';
    };

    // Pass 1: comment/description blocks + collect configs.
    std::vector<char> blanked(lines.size(), 0);
    {
        bool inComment = false, inDescription = false;
        for (size_t i = 0; i < lines.size(); ++i)
        {
            if (isTitle(i)) continue;
            const std::string tok = LowerFirstToken(StripComment(lines[i]));
            if (inComment)
            {
                if (tok == "end_comment") { inComment = false; continue; }
                blanked[i] = 1;
                res.commentLines++;
                continue;
            }
            if (inDescription)
            {
                if (tok == "end_description") { inDescription = false; continue; }
                blanked[i] = 1;
                res.descriptionLines++;
                continue;
            }
            if (tok == "comment") { inComment = true; res.commentBlocks++; continue; }
            if (tok == "description") { inDescription = true; continue; }
            if (tok == "sectionconfig" || tok == "section")
            {
                auto args = SplitWs(StripComment(lines[i]));
                // args[0] = keyword, args[1] = version, args[2..] = names
                for (size_t a = 2; a < args.size(); ++a)
                {
                    if (std::find(res.configs.begin(), res.configs.end(), args[a]) == res.configs.end())
                    {
                        // `section` names only count when no sectionconfig declared them yet;
                        // they are appended after explicitly declared ones below.
                        if (tok == "sectionconfig") res.configs.push_back(args[a]);
                    }
                    if (tok == "sectionconfig") break; // sectionconfig declares exactly one name
                }
            }
        }
        // Names used only by `section` lines (e.g. etk-2400 "section 0 Blue") are configs too.
        bool inC = false, inD = false;
        for (size_t i = 0; i < lines.size(); ++i)
        {
            if (isTitle(i)) continue;
            const std::string tok = LowerFirstToken(StripComment(lines[i]));
            if (inC) { if (tok == "end_comment") inC = false; continue; }
            if (inD) { if (tok == "end_description") inD = false; continue; }
            if (tok == "comment") { inC = true; continue; }
            if (tok == "description") { inD = true; continue; }
            if (tok != "section") continue;
            auto args = SplitWs(StripComment(lines[i]));
            for (size_t a = 2; a < args.size(); ++a)
                if (std::find(res.configs.begin(), res.configs.end(), args[a]) == res.configs.end())
                    res.configs.push_back(args[a]);
        }
    }

    // Active config
    res.requestedFound = true;
    if (!requestedConfig.empty())
    {
        if (std::find(res.configs.begin(), res.configs.end(), requestedConfig) != res.configs.end())
            res.activeConfig = requestedConfig;
        else
            res.requestedFound = false;
    }
    if (res.activeConfig.empty() && !res.configs.empty())
        res.activeConfig = res.configs.front();

    // Pass 2: section filtering.
    {
        bool inSection = false, includeSection = true;
        for (size_t i = 0; i < lines.size(); ++i)
        {
            if (isTitle(i) || blanked[i]) continue;
            const std::string tok = LowerFirstToken(StripComment(lines[i]));
            if (tok == "section")
            {
                auto args = SplitWs(StripComment(lines[i]));
                includeSection = false;
                for (size_t a = 2; a < args.size(); ++a)
                    if (args[a] == res.activeConfig) includeSection = true;
                inSection = true;
                if (includeSection) res.sectionBlocksIncluded++;
                else res.sectionBlocksExcluded++;
                continue; // keep the marker line (the loader counts it; no block change)
            }
            if (tok == "end_section")
            {
                inSection = false;
                includeSection = true;
                continue;
            }
            if (inSection && !includeSection)
            {
                if (!StripComment(lines[i]).empty()) res.excludedLines++;
                blanked[i] = 1;
            }
        }
    }

    std::string out;
    out.reserve(text.size());
    for (size_t i = 0; i < lines.size(); ++i)
    {
        if (!blanked[i]) out += lines[i];
        out += '\n';
    }
    res.text = std::move(out);
    return res;
}

std::vector<std::string> GetTruckSectionConfigs(const std::string& text)
{
    return PreprocessTruckText(text, "").configs;
}

// ---------------------------------------------------------------------------

CompatKeywordEntry& TruckCompatReport::Touch(const std::string& kw)
{
    for (auto& e : keywords)
        if (e.keyword == kw) return e;
    CompatKeywordEntry e;
    e.keyword = kw;
    if (const TruckKeywordInfo* info = FindTruckKeyword(kw))
    {
        e.status = info->status;
        e.note = info->note;
    }
    else
    {
        e.status = CompatStatus::Skipped;
        e.note = "Unknown keyword";
    }
    keywords.push_back(std::move(e));
    return keywords.back();
}

void TruckCompatReport::Downgrade(const std::string& kw, CompatStatus st, const std::string& note)
{
    CompatKeywordEntry& e = Touch(kw);
    auto rank = [](CompatStatus s) {
        switch (s)
        {
        case CompatStatus::Supported: return 0;
        case CompatStatus::Informational: return 0;
        case CompatStatus::Partial: return 1;
        case CompatStatus::Skipped: return 2;
        }
        return 0;
    };
    if (rank(st) >= rank(e.status)) e.status = st;
    if (!note.empty())
    {
        if (e.note.empty()) e.note = note;
        else if (e.note.find(note) == std::string::npos) e.note += "; " + note;
    }
}

void TruckCompatReport::AddUnique(std::vector<std::string>& v, const std::string& s)
{
    if (!s.empty() && std::find(v.begin(), v.end(), s) == v.end()) v.push_back(s);
}

const CompatKeywordEntry* TruckCompatReport::Find(const std::string& kw) const
{
    for (const auto& e : keywords)
        if (e.keyword == kw) return &e;
    return nullptr;
}

void TruckCompatReport::Clear()
{
    *this = TruckCompatReport();
}

int CountCompatStatus(const TruckCompatReport& report, CompatStatus st)
{
    int n = 0;
    for (const auto& e : report.keywords)
        if (e.status == st) ++n;
    return n;
}

std::vector<CompatCategory> BuildCompatCategories(const TruckCompatReport& report)
{
    static const char* kIds[] = {
        "geometry", "physics", "engine", "suspension", "materials", "interior", "animations",
        "mechanisms", "lights", "sounds", "aero", "marine", "scripts",
    };
    std::vector<CompatCategory> out;
    for (const char* id : kIds)
    {
        CompatCategory c;
        c.id = id;
        int used = 0, ok = 0, partial = 0, skipped = 0;
        std::vector<std::string> partialKw, skippedKw;
        for (const auto& e : report.keywords)
        {
            const TruckKeywordInfo* info = FindTruckKeyword(e.keyword);
            if (!info || std::strcmp(info->category, id) != 0) continue;
            // Terminators / pure markers are not "usage"
            used++;
            switch (e.status)
            {
            case CompatStatus::Supported:
            case CompatStatus::Informational: ok++; break;
            case CompatStatus::Partial: partial++; partialKw.push_back(e.keyword + (e.note.empty() ? "" : " (" + e.note + ")")); break;
            case CompatStatus::Skipped: skipped++; skippedKw.push_back(e.keyword + (e.note.empty() ? "" : " (" + e.note + ")")); break;
            }
        }
        if (used == 0) c.status = "none";
        else if (partial == 0 && skipped == 0) c.status = "ok";
        else if (ok == 0 && partial == 0) c.status = "missing";
        else c.status = "partial";

        std::string details;
        if (!partialKw.empty())
        {
            details += "partial: ";
            for (size_t i = 0; i < partialKw.size(); ++i) details += (i ? "; " : "") + partialKw[i];
        }
        if (!skippedKw.empty())
        {
            if (!details.empty()) details += " | ";
            details += "missing: ";
            for (size_t i = 0; i < skippedKw.size(); ++i) details += (i ? "; " : "") + skippedKw[i];
        }
        c.details = details;
        out.push_back(std::move(c));
    }
    return out;
}

std::vector<std::pair<std::string, double>> BuildCompatStats(const Actor& a)
{
    int commands = 0, rotatorPairs = 0;
    for (const auto& cp : a.ar_command_pairs)
        (cp.isRotator ? rotatorPairs : commands)++;
    int commandKeys = 0;
    for (int k = 1; k <= MAX_COMMANDS; ++k)
        if (!a.ar_command_key[k].beams.empty() || !a.ar_command_key[k].rotators.empty()) commandKeys++;

    std::vector<std::pair<std::string, double>> s;
    s.emplace_back("nodes", a.ar_num_nodes);
    s.emplace_back("beams", a.ar_num_beams);
    s.emplace_back("shocks", a.ar_num_shocks);
    s.emplace_back("wheels", a.ar_num_wheels);
    s.emplace_back("commands", commands);
    s.emplace_back("command_keys", commandKeys);
    s.emplace_back("hydros", static_cast<double>(a.ar_hydros.size() - std::min(a.ar_hydros.size(), a.ar_animators.size()))); // animators run as hydros too
    s.emplace_back("rotators", a.ar_num_rotators);
    s.emplace_back("flexbodies", static_cast<double>(a.ar_flexbody_defs.size()));
    s.emplace_back("props", static_cast<double>(a.ar_prop_defs.size()));
    s.emplace_back("cab_triangles", a.ar_num_cabs);
    s.emplace_back("flares", static_cast<double>(a.ar_flares.size()));
    s.emplace_back("managed_materials", static_cast<double>(a.ar_managed_materials.size()));
    s.emplace_back("ties", static_cast<double>(a.ar_ties.size()));
    s.emplace_back("ropes", static_cast<double>(a.ar_ropes.size()));
    s.emplace_back("hooks", static_cast<double>(a.ar_hooks.size()));
    s.emplace_back("slidenodes", static_cast<double>(a.ar_slidenodes.size()));
    s.emplace_back("lockgroups", static_cast<double>(a.ar_lockgroups.size()));
    s.emplace_back("triggers", static_cast<double>(a.ar_triggers.size()));
    s.emplace_back("animators", static_cast<double>(a.ar_animators.size()));
    s.emplace_back("soundsources", static_cast<double>(a.ar_soundsources.size()));
    s.emplace_back("exhausts", static_cast<double>(a.ar_exhausts.size()));
    s.emplace_back("cinecams", static_cast<double>(a.ar_cinecam_nodes.size()));
    s.emplace_back("videocameras", static_cast<double>(a.ar_videocameras.size()));
    s.emplace_back("collision_boxes", static_cast<double>(a.ar_collision_box_nodes.size()));
    s.emplace_back("has_engine", a.ar_engine ? 1.0 : 0.0);
    s.emplace_back("dry_mass_kg", a.ar_dry_mass);
    s.emplace_back("total_mass_kg", a.ar_total_mass);
    return s;
}

} // namespace RoR

// ---------------------------------------------------------------------------
// Actor members related to the truck-file compatibility layer
// ---------------------------------------------------------------------------

namespace RoR {

void Actor::UpdateCollisionBoundingBoxes()
{
    // Upstream Actor::UpdateBoundingBoxes (collision box part) + PadBoundingBox
    ar_collision_bounding_boxes.resize(ar_collision_box_nodes.size());
    for (size_t bi = 0; bi < ar_collision_box_nodes.size(); ++bi)
    {
        Ogre::AxisAlignedBox box = Ogre::AxisAlignedBox::BOX_NULL;
        for (NodeNum_t n : ar_collision_box_nodes[bi])
        {
            if (n < 0 || n >= ar_num_nodes) continue;
            box.merge(ar_nodes[n].AbsPosition);
        }
        if (!box.isNull())
        {
            box.setMinimum(box.getMinimum() - BOUNDING_BOX_PADDING);
            box.setMaximum(box.getMaximum() + BOUNDING_BOX_PADDING);
        }
        ar_collision_bounding_boxes[bi] = box;
    }
}

bool Actor::CheckCollAabbIntersect(Actor& a, Actor& b)
{
    // Upstream ActorManager::CheckActorCollAabbIntersect
    const bool aBoxes = a.HasCollisionBoxes();
    const bool bBoxes = b.HasCollisionBoxes();
    if (!aBoxes && !bBoxes)
        return a.ar_bounding_box.intersects(b.ar_bounding_box);
    if (aBoxes) a.UpdateCollisionBoundingBoxes();
    if (bBoxes) b.UpdateCollisionBoundingBoxes();
    if (!aBoxes)
    {
        for (const auto& bb : b.ar_collision_bounding_boxes)
            if (bb.intersects(a.ar_bounding_box)) return true;
        return false;
    }
    if (!bBoxes)
    {
        for (const auto& ba : a.ar_collision_bounding_boxes)
            if (ba.intersects(b.ar_bounding_box)) return true;
        return false;
    }
    for (const auto& ba : a.ar_collision_bounding_boxes)
        for (const auto& bb : b.ar_collision_bounding_boxes)
            if (ba.intersects(bb)) return true;
    return false;
}

void Actor::ComputeSpawnFrame(Ogre::Vector3& up, Ogre::Vector3& fwd) const
{
    // Actor-local frame of the spawn pose: up = spawn up, forward = camera direction (or the longest
    // horizontal extent of the node cloud when the truck has no usable camera), both orthonormal.
    up = (m_spawn_rotation * Ogre::Vector3::UNIT_Y).normalisedCopy();
    fwd = (ar_num_cameras > 0) ? GetDirection() : Ogre::Vector3::ZERO;
    fwd -= up * fwd.dotProduct(up);
    if (fwd.squaredLength() < 0.01f && ar_num_nodes > 0)
    {
        Ogre::Vector3 mn(1e30f), mx(-1e30f);
        for (int i = 0; i < ar_num_nodes; ++i)
        {
            const Ogre::Vector3 l = m_spawn_rotation.Inverse() * ar_nodes[i].RelPosition;
            mn.makeFloor(l);
            mx.makeCeil(l);
        }
        const Ogre::Vector3 ext = mx - mn;
        fwd = m_spawn_rotation * ((ext.x >= ext.z) ? Ogre::Vector3::UNIT_X : Ogre::Vector3::UNIT_Z);
    }
    if (fwd.squaredLength() < 1e-6f) fwd = Ogre::Vector3::UNIT_X;
    fwd.normalise();
}

void Actor::FinalizeTruckMetadata(int numCollisionBoxes)
{
    // ---- collisionboxes: node lists from the final per-node box id (re-assignment like upstream)
    ar_collision_box_nodes.assign(static_cast<size_t>(std::max(0, numCollisionBoxes)), {});
    for (int i = 0; i < ar_num_nodes; ++i)
    {
        const int id = ar_nodes[i].nd_coll_bbox_id;
        if (id >= 0 && id < numCollisionBoxes)
            ar_collision_box_nodes[static_cast<size_t>(id)].push_back(static_cast<NodeNum_t>(i));
    }
    UpdateCollisionBoundingBoxes();

    // ---- command pair metadata (actor-local frame from spawn pose)
    Ogre::Vector3 up, fwd;
    ComputeSpawnFrame(up, fwd);
    Ogre::Vector3 lat = up.crossProduct(fwd);
    if (lat.squaredLength() < 1e-6f) lat = Ogre::Vector3::UNIT_Z;
    lat.normalise();

    std::vector<std::vector<NodeNum_t>> pairNodes(ar_command_pairs.size());
    for (size_t pi = 0; pi < ar_command_pairs.size(); ++pi)
    {
        auto& cp = ar_command_pairs[pi];
        auto& nodes = pairNodes[pi];
        if (cp.isRotator)
        {
            cp.motion = "rotation";
            cp.lengthMin = cp.lengthMax = 0.0f;
            if (cp.rotatorIndex >= 0 && cp.rotatorIndex < ar_num_rotators)
            {
                const rotator_t& r = ar_rotators[cp.rotatorIndex];
                nodes.push_back(r.axis1);
                nodes.push_back(r.axis2);
                for (int k = 0; k < 4; ++k) { nodes.push_back(r.nodes1[k]); nodes.push_back(r.nodes2[k]); }
            }
            continue;
        }
        float cu = 0.f, cf = 0.f, cl = 0.f;
        float lmin = 1e30f, lmax = -1e30f;
        auto addBeam = [&](int bi, float sb, float lb) {
            if (bi < 0 || bi >= ar_num_beams || !ar_beams[bi].p1 || !ar_beams[bi].p2) return;
            const beam_t& b = ar_beams[bi];
            Ogre::Vector3 d = b.p2->AbsPosition - b.p1->AbsPosition;
            if (d.squaredLength() < 1e-8f) return;
            d.normalise();
            const float stroke = std::max(0.01f, std::fabs(lb - sb) * b.refL);
            const float u = d.dotProduct(up), f = d.dotProduct(fwd), l = d.dotProduct(lat);
            cu += stroke * u * u;
            cf += stroke * f * f;
            cl += stroke * l * l;
            lmin = std::min(lmin, b.refL * std::min(sb, lb));
            lmax = std::max(lmax, b.refL * std::max(sb, lb));
            nodes.push_back(b.p1->pos);
            nodes.push_back(b.p2->pos);
        };
        if (!cp.beamRefs.empty())
            for (const auto& br : cp.beamRefs) addBeam(br.beamIdx, br.shortBound, br.longBound);
        else
            for (int bi : cp.beamIndices) addBeam(bi, cp.shortBound, cp.longBound);
        const float tot = cu + cf + cl;
        if (tot <= 0.f) cp.motion = "mixed";
        else if (cu / tot >= 0.6f) cp.motion = "vertical";
        else if (cf / tot >= 0.6f) cp.motion = "longitudinal";
        else if (cl / tot >= 0.6f) cp.motion = "lateral";
        else cp.motion = "mixed";
        cp.lengthMin = (lmin < 1e29f) ? lmin : 0.f;
        cp.lengthMax = (lmax > -1e29f) ? std::min(lmax, 1000.0f) : 0.f; // winch-style huge bounds capped
    }
    // Groups: pairs sharing any node
    {
        std::vector<int> parent(ar_command_pairs.size());
        for (size_t i = 0; i < parent.size(); ++i) parent[i] = static_cast<int>(i);
        std::function<int(int)> find = [&](int x) { return parent[x] == x ? x : (parent[x] = find(parent[x])); };
        std::unordered_map<NodeNum_t, int> owner;
        for (size_t pi = 0; pi < pairNodes.size(); ++pi)
        {
            for (NodeNum_t n : pairNodes[pi])
            {
                auto it = owner.find(n);
                if (it == owner.end()) owner[n] = static_cast<int>(pi);
                else
                {
                    const int ra = find(it->second), rb = find(static_cast<int>(pi));
                    if (ra != rb) parent[rb] = ra;
                }
            }
        }
        std::unordered_map<int, int> rootToGroup;
        for (size_t pi = 0; pi < ar_command_pairs.size(); ++pi)
        {
            const int r = find(static_cast<int>(pi));
            auto it = rootToGroup.find(r);
            if (it == rootToGroup.end()) it = rootToGroup.emplace(r, static_cast<int>(rootToGroup.size())).first;
            ar_command_pairs[pi].group = it->second;
        }
    }

    // ---- report notes
    ar_compat.name = ar_design_name;

    auto joinList = [](const std::vector<std::string>& v) {
        std::string s;
        for (size_t i = 0; i < v.size(); ++i) s += (i ? ", " : "") + v[i];
        return s;
    };
    if (!ar_compat.propAnimSourcesMissing.empty())
        ar_compat.Downgrade("add_animation", CompatStatus::Partial, "sources not animated: " + joinList(ar_compat.propAnimSourcesMissing));
    if (!ar_compat.propAnimModesMissing.empty())
        ar_compat.Downgrade("add_animation", CompatStatus::Partial, "modes ignored: " + joinList(ar_compat.propAnimModesMissing));
    if (!ar_compat.animatorOptionsMissing.empty())
        ar_compat.Downgrade("animators", CompatStatus::Partial, "options/sources not supported: " + joinList(ar_compat.animatorOptionsMissing));
    if (ar_occupants.airbags.found)
    {
        const auto& bags = ar_occupants.airbags;
        auto& e = ar_compat.Touch("airbags");
        e.count = 1;
        e.entries = static_cast<int>(bags.modules.size());
        std::string notes;
        for (const auto& i : bags.issues)
            notes += (notes.empty() ? "" : "; ") + (i.line > 0 ? "line " + std::to_string(i.line) + ": " : std::string()) + i.text;
        if (!notes.empty()) ar_compat.Downgrade("airbags", CompatStatus::Partial, notes);
    }
    if (ar_occupants.found)
    {
        CompatKeywordEntry& e = ar_compat.Touch("occupants");
        e.count = 1;
        e.entries = static_cast<int>(ar_occupants.seats.size());
        std::string notes;
        if (ar_occupants.version > 1)
            notes = "version " + std::to_string(ar_occupants.version) + " is newer than this build reads";
        for (const auto& i : ar_occupants.issues)
            notes += (notes.empty() ? "" : "; ") + (i.line > 0 ? "line " + std::to_string(i.line) + ": " : std::string()) + i.text;
        if (!notes.empty()) ar_compat.Downgrade("occupants", CompatStatus::Partial, notes);
    }
    if (!ar_compat.requestedConfigFound && !ar_compat.requestedConfig.empty())
    {
        const char* kw = ar_compat.Find("sectionconfig") ? "sectionconfig" : "section";
        ar_compat.Downgrade(kw, CompatStatus::Supported,
            "requested config '" + ar_compat.requestedConfig + "' not found, using '" + ar_compat.activeConfig + "'");
    }
    if (const CompatKeywordEntry* e = ar_compat.Find("section"))
    {
        (void)e;
        ar_compat.Downgrade("section", CompatStatus::Supported, "active config: " + (ar_compat.activeConfig.empty() ? std::string("<none>") : ar_compat.activeConfig));
    }
}

} // namespace RoR
