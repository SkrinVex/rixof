/*
    This source file is part of Rixof (Rigs of Rods port).

    Rigs of Rods is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License version 3, as
    published by the Free Software Foundation.
*/

// Truck-file compatibility support:
//  - keyword table (block vs. directive, Rixof support status, report category)
//  - text preprocessor for `comment`/`end_comment`, `description`/`end_description`
//    and section configs (`sectionconfig`, `section`, `end_section`)
//  - compatibility report data (filled by Actor::LoadFromTruckText) and the
//    category summary built from it.

#pragma once

#include <map>
#include <string>
#include <vector>

namespace RoR {

class Actor;

enum class CompatStatus : unsigned char
{
    Supported = 0,
    Partial,
    Skipped,
    Informational,
};

const char* CompatStatusName(CompatStatus s); // "supported" | "partial" | "skipped" | "informational"

enum class TruckKwKind : unsigned char
{
    Block,     // starts a block; following data lines belong to it
    Directive, // single line; does NOT change the current block
};

struct TruckKeywordInfo
{
    const char*  name;
    TruckKwKind  kind;
    CompatStatus status;   // default status in Rixof
    const char*  category; // "geometry", "physics", ... or "" (meta / not categorised)
    const char*  note;
};

// Lower-case keyword lookup. Returns nullptr for non-keywords (data lines).
const TruckKeywordInfo* FindTruckKeyword(const std::string& lowerTok);

// Prop `add_animation` sources evaluated by the Rixof runtime (GDExtension prop updater).
bool IsPropAnimSourceSupported(const std::string& source);
// Prop `add_animation` source names known to upstream RoR (for unknown-source notes).
bool IsUpstreamPropAnimSource(const std::string& source);

// ---------------------------------------------------------------------------
// Preprocessor
// ---------------------------------------------------------------------------

struct TruckPreprocessResult
{
    std::string text;                 // same number of lines; removed lines are blank
    std::vector<std::string> configs; // declared configs in declaration order
    std::string activeConfig;         // config used to filter `section` blocks ("" = none)
    bool requestedFound = true;       // false if a non-empty requested config did not exist
    int commentBlocks = 0;
    int commentLines = 0;
    int descriptionLines = 0;
    int sectionBlocksIncluded = 0;
    int sectionBlocksExcluded = 0;
    int excludedLines = 0;
};

// Section config semantics (legacy RoR 0.3x SerializedRig, compatible with the
// upstream module system for the common case):
//   sectionconfig <ver> <name>        declares a config (declaration order kept)
//   section <ver> <name1> [name2...]  lines until `end_section` are used only if
//                                     the active config is one of the names
//   end_section
// Lines inside a section keep the currently open block (nodes, flexbodies...).
// Configs named only by `section` lines (no `sectionconfig`) are declared too.
// Default config: first declared (upstream picks sectionconfigs[0] when none or
// an unknown one is requested).
TruckPreprocessResult PreprocessTruckText(const std::string& text, const std::string& requestedConfig);
std::vector<std::string> GetTruckSectionConfigs(const std::string& text);

// ---------------------------------------------------------------------------
// Report
// ---------------------------------------------------------------------------

struct CompatKeywordEntry
{
    std::string  keyword;
    int          count = 0;   // number of keyword lines
    int          entries = 0; // data lines consumed by the block
    CompatStatus status = CompatStatus::Supported;
    std::string  note;
};

struct CompatCategory
{
    std::string id;
    std::string status; // "ok" | "partial" | "missing" | "none"
    std::string details;
};

struct TruckCompatReport
{
    std::string name;
    std::vector<std::string> configs;
    std::string activeConfig;
    std::string requestedConfig;
    bool requestedConfigFound = true;
    std::string defaultSkin;
    int orphanLines = 0;           // data lines outside any block
    int excludedSectionLines = 0;  // lines dropped by the section config filter
    int commentBlocks = 0;

    std::vector<CompatKeywordEntry> keywords; // first-seen order

    // Detail lists collected while loading (unique, first-seen order)
    std::vector<std::string> propAnimSourcesUsed;
    std::vector<std::string> propAnimSourcesMissing;
    std::vector<std::string> propAnimModesMissing;
    std::vector<std::string> animatorOptionsMissing;
    std::vector<std::string> inertiaFunctionsMissing;

    CompatKeywordEntry& Touch(const std::string& kw);           // find-or-create with table defaults
    void CountKeyword(const std::string& kw) { Touch(kw).count++; }
    void CountEntry(const std::string& kw) { Touch(kw).entries++; }
    void Downgrade(const std::string& kw, CompatStatus st, const std::string& note); // only lowers support
    static void AddUnique(std::vector<std::string>& v, const std::string& s);
    const CompatKeywordEntry* Find(const std::string& kw) const;
    void Clear();
};

// Category summary (geometry, physics, engine, suspension, materials, interior,
// animations, mechanisms, lights, sounds, aero, marine, scripts).
std::vector<CompatCategory> BuildCompatCategories(const TruckCompatReport& report);
int CountCompatStatus(const TruckCompatReport& report, CompatStatus st);
// Numeric stats of a loaded actor (nodes, beams, wheels, commands, ...)
std::vector<std::pair<std::string, double>> BuildCompatStats(const Actor& actor);

} // namespace RoR
