/*
    This source file is part of Rigs of Rods Android Port (Rixof)
    The `occupants` section of a .truck file. Format: docs/OCCUPANTS.md
*/

#include "RoROccupants.h"

#include <algorithm>
#include <cmath>
#include <cstdlib>
#include <stdexcept>

namespace RoR {

namespace {

using Tokens = std::vector<std::string>;

std::string Lower(std::string s)
{
    for (char& c : s)
        if (c >= 'A' && c <= 'Z') c = static_cast<char>(c - 'A' + 'a');
    return s;
}

Tokens Split(const std::string& line)
{
    Tokens out;
    std::string cur;
    for (char c : line)
    {
        if (c == ';') break;
        if (c == ' ' || c == '\t' || c == ',' || c == '\r' || c == '\v' || c == '\f')
        {
            if (!cur.empty()) out.push_back(std::move(cur));
            cur.clear();
        }
        else cur += c;
    }
    if (!cur.empty()) out.push_back(std::move(cur));
    return out;
}

[[noreturn]] void Fail(const std::string& why) { throw std::runtime_error(why); }

const std::string& Word(const Tokens& t, size_t i)
{
    if (i >= t.size()) Fail("not enough values");
    return t[i];
}

float Num(const Tokens& t, size_t i)
{
    const std::string& s = Word(t, i);
    char* end = nullptr;
    const float v = std::strtof(s.c_str(), &end);
    if (end != s.c_str() + s.size()) Fail("'" + s + "' is not a number");
    if (!std::isfinite(v)) Fail("'" + s + "' is not a finite number");
    return v;
}

int Int(const Tokens& t, size_t i)
{
    const std::string& s = Word(t, i);
    char* end = nullptr;
    const long v = std::strtol(s.c_str(), &end, 10);
    if (end != s.c_str() + s.size() || v < -1000000 || v > 1000000) Fail("'" + s + "' is not a whole number");
    return static_cast<int>(v);
}

Ogre::Vector3 Vec(const Tokens& t, size_t i) { return Ogre::Vector3(Num(t, i), Num(t, i + 1), Num(t, i + 2)); }

int Side(const std::string& s)
{
    if (s == "L") return 0;
    if (s == "R") return 1;
    Fail("hand must be L or R");
}

float Clock(const Tokens& t, size_t i, int side)
{
    const float v = Num(t, i), lo = side == 0 ? 6.f : 0.f;
    if (v < lo || v > lo + 6.f) Fail(side == 0 ? "left hand positions are 6..12" : "right hand positions are 0..6");
    return v;
}

float Radius(const Tokens& t, size_t i)
{
    const float v = Num(t, i);
    if (v < 0.05f || v > 0.6f) Fail("wheel radius must be 0.05..0.6");
    return v;
}

void AirbagLine(OccupantSection::Airbags& bags, const Tokens& t, int line)
{
    const std::string k = Lower(t[0]);
    if (k == "version" && t.size() == 2)
    {
        bags.version = Int(t, 1);
        return;
    }
    if (k == "threshold" && t.size() == 2)
    {
        const float v = Num(t, 1);
        if (v < 3.f || v > 30.f) Fail("threshold must be 3..30 m/s");
        bags.threshold = v;
        return;
    }
    if (k != "bag" || t.size() != 9) Fail("expected bag seat x y z tilt width height depth");
    FrontalAirbag m;
    m.line = line;
    m.seat = t[1];
    m.mount = Vec(t, 2);
    m.tilt = Num(t, 5);
    m.size = Vec(t, 6);
    if (std::abs(m.tilt) > 60.f) Fail("tilt must be -60..60 degrees");
    for (float v : {m.size.x, m.size.y, m.size.z})
        if (v < 0.1f || v > 1.f) Fail("airbag dimensions must be 0.1..1 m");
    if (std::any_of(bags.modules.begin(), bags.modules.end(), [&](const auto& b) { return b.seat == m.seat; }))
        Fail("duplicate airbag for seat " + m.seat);
    bags.modules.push_back(m);
}

struct Parser
{
    OccupantSection& out;
    int seat = -1;          // index of the seat the following lines belong to
    bool seatFailed = false;

    void Line(const Tokens& t)
    {
        const std::string k = Lower(t[0]);
        if (k == "version") { out.version = Int(t, 1); return; }
        if (k == "driver")
        {
            if (Word(t, 1) != "auto" && t[1] != "off") Fail("driver must be auto or off");
            out.driverOff = t[1] == "off";
            return;
        }
        if (k == "attach")
        {
            const int n[3] = {Int(t, 1), Int(t, 2), Int(t, 3)};
            if (n[0] == n[1] || n[1] == n[2] || n[0] == n[2]) Fail("attach needs three different nodes");
            std::copy(n, n + 3, out.attach);
            out.hasAttach = true;
            return;
        }
        if (k == "seat")
        {
            seat = -1;
            seatFailed = true;
            AddSeat(t);
            seatFailed = false;
            return;
        }

        static const char* const SEAT_WORDS[] = {
            "wheel", "grip", "regrip", "regrip_time", "lever", "lever_return", "legs", "pedals", "hands", "hold"};
        if (std::none_of(std::begin(SEAT_WORDS), std::end(SEAT_WORDS), [&](const char* w) { return k == w; }))
            Fail("unknown word '" + t[0] + "'");
        if (seat < 0) Fail(seatFailed ? "belongs to a seat that was skipped" : "'" + k + "' before the first seat");
        SeatLine(k, t, out.seats[static_cast<size_t>(seat)]);
    }

    void AddSeat(const Tokens& t)
    {
        OccupantSeat s;
        s.name = Word(t, 1);
        if (Word(t, 2) != "driver" && t[2] != "passenger") Fail("role must be driver or passenger");
        s.driver = t[2] == "driver";
        for (const auto& o : out.seats)
        {
            if (o.name == s.name) Fail("seat '" + s.name + "' already exists");
            if (o.driver && s.driver) Fail("there is already a driver");
        }
        s.hip = Vec(t, 3);
        s.recline = Num(t, 6);
        s.yaw = Num(t, 7);
        s.scale = Num(t, 8);
        if (s.scale < 0.4f || s.scale > 1.5f) Fail("size must be 0.4..1.5");
        if (std::fabs(s.recline) > 90.f) Fail("backrest angle must be -90..90");
        out.seats.push_back(s);
        seat = static_cast<int>(out.seats.size()) - 1;
    }

    static void SeatLine(const std::string& k, const Tokens& t, OccupantSeat& s)
    {
        if (k == "wheel")
        {
            if (Word(t, 1) == "auto")
            {
                const float r = t.size() > 2 ? Radius(t, 2) : 0.f;
                s.wheel = OccupantSeat::WHEEL_AUTO;
                s.wheelRadius = r;
                return;
            }
            const Ogre::Vector3 c = Vec(t, 1);
            const float tilt = Num(t, 4), radius = Radius(t, 5), turn = Num(t, 6);
            s.wheel = OccupantSeat::WHEEL_MANUAL;
            s.wheelCenter = c;
            s.wheelTilt = tilt;
            s.wheelRadius = radius;
            s.wheelTurn = turn;
        }
        else if (k == "grip")
        {
            const int side = Side(Word(t, 1));
            s.grip[side] = Clock(t, 2, side);
        }
        else if (k == "regrip")
        {
            const int side = Side(Word(t, 1));
            if (Word(t, 2) != "cw" && t[2] != "ccw") Fail("direction must be cw or ccw");
            const bool cw = t[2] == "cw";
            const float a = Clock(t, 3, side), b = Clock(t, 4, side);
            if (cw ? a <= b : a >= b) Fail("the hand must move against the rotation");
            s.regrip[side][cw ? 0 : 1][0] = a;
            s.regrip[side][cw ? 0 : 1][1] = b;
        }
        else if (k == "regrip_time")
        {
            const float time = Num(t, 1), lift = Num(t, 2);
            if (time < 0.02f || time > 3.f || lift < 0.f || lift > 0.3f) Fail("regrip_time is out of range");
            s.regripTime = time;
            s.regripLift = lift;
        }
        else if (k == "lever")
        {
            const std::string name = Word(t, 1);
            const int side = Side(Word(t, 2));
            OccupantLeverAxis a;
            a.knob = Vec(t, 3);
            a.pivot = Vec(t, 6);
            a.axis = Vec(t, 9);
            a.degrees = Num(t, 12);
            if (a.axis.length() < 1e-4f) Fail("lever axis is zero");
            if (Word(t, 13) == "gear" && (Word(t, 14) == "gear" || t[14] == "auto"))
            {
                a.gear = true;
                a.gearAuto = t[14] == "auto";
            }
            else { a.keyPlus = Int(t, 13); a.keyMinus = Int(t, 14); }
            auto it = std::find_if(s.levers.begin(), s.levers.end(), [&](const OccupantLever& l) { return l.name == name; });
            if (it == s.levers.end())
            {
                s.levers.push_back({name, side, {}});
                it = s.levers.end() - 1;
            }
            else if (it->side != side) Fail("one lever in two hands");
            it->axes.push_back(a);
        }
        else if (k == "lever_return")
        {
            const float v = Num(t, 1);
            if (v < 0.f) Fail("lever_return must not be negative");
            s.leverReturn = v;
        }
        else if (k == "legs")
        {
            const Ogre::Vector3 l = Vec(t, 1), r = Vec(t, 4);
            s.legs[0] = l;
            s.legs[1] = r;
            s.hasLegs = true;
        }
        else if (k == "pedals")
        {
            if (t.size() != 7 && t.size() != 10) Fail("pedals: two or three points, gas, brake and clutch");
            Ogre::Vector3 p[3];
            const int n = t.size() == 10 ? 3 : 2;
            for (int i = 0; i < n; ++i) p[i] = Vec(t, 1 + static_cast<size_t>(i) * 3);
            std::copy(p, p + n, s.pedals);
            s.pedalCount = n;
        }
        else if (k == "hold")
        {
            OccupantHold h;
            const int side = Side(Word(t, 1));
            h.point = Vec(t, 2);
            h.reach = Vec(t, 5);
            for (size_t i = 0; i < 3; ++i) h.nodes[i] = Int(t, 8 + i);
            if (h.reach.length() < 1e-4f) Fail("finger direction is zero");
            h.set = true;
            s.hold[side] = h;
        }
        else // hands
        {
            if (Word(t, 1) != "knees" && t[1] != "auto") Fail("hands must be knees or auto");
            s.hands = t[1] == "knees" ? OccupantSeat::HANDS_KNEES : OccupantSeat::HANDS_AUTO;
        }
    }
};

} // namespace

std::string ExtractOccupantSection(const std::string& truckText, OccupantSection& out)
{
    out = OccupantSection();
    std::string rest;
    Parser parser{out};
    enum class Block { None, Seats, Airbags, Skip };
    Block block = Block::None;
    bool comment = false;
    auto& bags = out.airbags;
    int number = 0;
    for (size_t pos = 0; pos < truckText.size();)
    {
        const size_t nl = truckText.find('\n', pos);
        const size_t next = nl == std::string::npos ? truckText.size() : nl + 1;
        const std::string line = truckText.substr(pos, (nl == std::string::npos ? next : nl) - pos);
        const size_t start = pos;
        pos = next;
        ++number;

        const Tokens t = Split(line);
        const std::string word = t.empty() ? std::string() : Lower(t[0]);
        if (block == Block::None)
        {
            if (word == "comment" || word == "description") comment = true;
            else if (word == "end_comment" || word == "end_description") comment = false;
            if (number == 1 || comment || t.size() != 1 || (word != "occupants" && word != "airbags"))
            {
                rest.append(truckText, start, next - start);
                continue;
            }
            const bool seats = word == "occupants";
            bool& found = seats ? out.found : bags.found;
            block = found ? Block::Skip : (seats ? Block::Seats : Block::Airbags);
            if (found) (seats ? out.issues : bags.issues).push_back({number, "a second " + word + " section, skipped"});
            found = true;
        }
        else if (word == "end") block = Block::None;
        else if (!t.empty() && block != Block::Skip)
        {
            const bool seats = block == Block::Seats;
            try
            {
                if (seats) parser.Line(t);
                else AirbagLine(bags, t, number);
            }
            catch (const std::exception& e) { (seats ? out.issues : bags.issues).push_back({number, e.what()}); }
        }
        if (nl != std::string::npos) rest += '\n';
    }
    // A module only exists at a named, forward-facing seat. Resolve after both blocks.
    if (bags.version != 1)
    {
        bags.issues.push_back({0, "unsupported airbags version"});
        bags.modules.clear();
    }
    auto& modules = bags.modules;
    for (auto it = modules.begin(); it != modules.end();)
    {
        const auto seat = std::find_if(out.seats.begin(), out.seats.end(), [&](const auto& o) { return o.name == it->seat; });
        if (seat == out.seats.end() || seat->yaw != 0.f || (seat->driver && out.driverOff))
            bags.issues.push_back({it->line, "no forward-facing seat " + it->seat});
        else if (seat->hip.distance(it->mount) > 1.5f)
            bags.issues.push_back({it->line, "airbag too far from seat " + it->seat});
        else if (it - modules.begin() >= 2)
            bags.issues.push_back({it->line, "at most two frontal airbags"});
        else
        {
            it->driver = seat->driver;
            ++it;
            continue;
        }
        it = modules.erase(it);
    }
    return rest;
}

void ValidateOccupantNodes(OccupantSection& s, int nodeCount)
{
    const auto valid = [&](const int* n) {
        return std::all_of(n, n + 3, [&](int i) { return i >= 0 && i < nodeCount; });
    };
    if (s.hasAttach && !valid(s.attach))
    {
        s.issues.push_back({0, "attach: no such node, the vehicle frame is used"});
        s.hasAttach = false;
    }
    for (auto& seat : s.seats)
        for (auto& h : seat.hold)
            if (h.set && !valid(h.nodes))
            {
                s.issues.push_back({0, "hold: no such node in seat " + seat.name});
                h.set = false;
            }
}

} // namespace RoR
