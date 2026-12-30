/*
    This source file is part of Rigs of Rods
    Copyright 2005-2012 Pierre-Michel Ricordel
    Copyright 2007-2012 Thomas Fischer
    Copyright 2013-2024 Petr Ohlidal

    Rigs of Rods is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License version 3, as
    published by the Free Software Foundation.
*/

// Actor: Multiplayer soft-body network sync.
// Split out of RoRActor.cpp; shared declarations live in RoRActor.h.

#include "RoRActor.h"
#include "ApproxMath.h"
#include "Collisions.h"
#include "DynamicCollisions.h"

#include <algorithm>
#include <cstring>
#include <cctype>
#include <charconv>
#include <cmath>
#include <fstream>
#include <sstream>

using namespace Ogre;
using namespace RoR;


// ----------------------------------------------------------------------------
// Multiplayer Soft-Body Network Sync (RoRnet half-float node compression + proxy)
// ----------------------------------------------------------------------------
namespace {

static constexpr uint32_t ROR_NET_MAGIC = 0x31524F52u;         // "ROR1" full soft-body frame
static constexpr uint32_t ROR_NET_MAGIC_COMPACT = 0x32524F52u; // "ROR2" compact kinematic+effects frame (~100B)

#pragma pack(push, 1)
struct NetStateHeader
{
    uint32_t magic;
    uint32_t timestamp_ms;
    uint16_t non_tyre_count;
    uint16_t wheel_count;
    float    center_pos[3];
    float    forward_dir[3];
    float    up_dir[3];
    float    rpm;
    float    throttle;
    float    brake;
    float    steer;
    float    wheel_speed;
    int16_t  gear;
    uint16_t flags;
};
#pragma pack(pop)

enum NetStateFlags : uint16_t
{
    NF_ENGINE_RUN   = 1u << 0,
    NF_ENGINE_CONT  = 1u << 1,
    NF_PBRAKE       = 1u << 2,
    NF_HEADLIGHTS   = 1u << 3,
    NF_BRAKING      = 1u << 4,
    NF_REVERSE      = 1u << 5,
    NF_BLINK_LEFT   = 1u << 6,
    NF_BLINK_RIGHT  = 1u << 7,
    NF_BLINK_WARN   = 1u << 8,
    NF_CPARTICLES   = 1u << 9, // custom 'particles' emitters on (upstream NETMASK_PARTICLE); ignored by older peers
    NF_HIGHBEAM     = 1u << 10,
    NF_FOGLIGHTS    = 1u << 11,
    NF_BEACONS      = 1u << 12,
    NF_BATTERY_DEAD = 1u << 13,
    NF_PAUSED       = 1u << 14,
};

static uint16_t FloatToHalf(float f)
{
    uint32_t x = 0;
    std::memcpy(&x, &f, 4);
    const uint32_t sign = (x >> 16) & 0x8000u;
    int exp = static_cast<int>((x >> 23) & 0xFFu) - 127 + 15;
    uint32_t mant = x & 0x007FFFFFu;
    if (exp <= 0)
    {
        if (exp < -10) return static_cast<uint16_t>(sign);
        mant = (mant | 0x00800000u) >> (1 - exp);
        return static_cast<uint16_t>(sign | ((mant + 0x00001000u) >> 13));
    }
    if (exp >= 31)
        return static_cast<uint16_t>(sign | 0x7BFFu);
    return static_cast<uint16_t>(sign | (static_cast<uint32_t>(exp) << 10) | ((mant + 0x00001000u) >> 13));
}

static float HalfToFloat(uint16_t h)
{
    const uint32_t sign = (static_cast<uint32_t>(h & 0x8000u)) << 16;
    uint32_t exp = (h >> 10) & 0x1Fu;
    uint32_t mant = h & 0x03FFu;
    uint32_t out = 0;
    if (exp == 0)
    {
        if (mant == 0)
        {
            out = sign;
        }
        else
        {
            exp = 1;
            while ((mant & 0x0400u) == 0) { mant <<= 1; --exp; }
            mant &= 0x03FFu;
            out = sign | ((exp + (127 - 15)) << 23) | (mant << 13);
        }
    }
    else if (exp == 31)
    {
        out = sign | 0x7F800000u | (mant << 13);
    }
    else
    {
        out = sign | ((exp + (127 - 15)) << 23) | (mant << 13);
    }
    float f = 0.0f;
    std::memcpy(&f, &out, 4);
    return f;
}

static Matrix3 BuildOrthonormalFrame(const Vector3& fwdIn, const Vector3& upIn)
{
    Vector3 fwd = fwdIn;
    if (fwd.squaredLength() < 1e-8f) fwd = Vector3::UNIT_X;
    else fwd /= std::sqrt(fwd.squaredLength());

    Vector3 up = upIn;
    if (up.squaredLength() < 1e-8f) up = Vector3::UNIT_Y;
    else up /= std::sqrt(up.squaredLength());

    Vector3 right = fwd.crossProduct(up);
    if (right.squaredLength() < 1e-8f)
    {
        Vector3 alt = (std::fabs(fwd.y) < 0.9f) ? Vector3::UNIT_Y : Vector3::UNIT_Z;
        right = fwd.crossProduct(alt);
    }
    right /= std::sqrt(right.squaredLength());
    Vector3 orthoUp = right.crossProduct(fwd);
    orthoUp /= std::sqrt(std::max(1e-12f, orthoUp.squaredLength()));

    Matrix3 m;
    m.SetColumn(0, fwd);
    m.SetColumn(1, orthoUp);
    m.SetColumn(2, right);
    return m;
}

} // namespace

void Actor::BuildNetworkNodeTable()
{
    m_net_non_tyre_nodes.clear();
    m_net_non_tyre_nodes.reserve(ar_num_nodes);
    for (int i = 0; i < ar_num_nodes; ++i)
    {
        if (!ar_nodes[i].nd_tyre_node)
            m_net_non_tyre_nodes.push_back(i);
    }
    if (!m_net_rest_basis_ready && ar_num_nodes > 0 && ar_initial_node_positions.size() >= static_cast<size_t>(ar_num_nodes))
    {
        Vector3 restCenter = Vector3::ZERO;
        int cnt = 0;
        if (!ar_chassis_center_nodes.empty())       // the centre the sender means, see CalculateAveragePosition()
        {
            for (NodeNum_t ni : ar_chassis_center_nodes)
                if (ni >= 0 && ni < ar_num_nodes) { restCenter += ar_initial_node_positions[ni]; ++cnt; }
        }
        if (cnt == 0)
        {
            for (int i = 0; i < ar_num_nodes; ++i) restCenter += ar_initial_node_positions[i];
            cnt = ar_num_nodes;
        }
        m_net_rest_center = restCenter / static_cast<float>(std::max(1, cnt));
        Vector3 restFwd = Vector3::UNIT_X;
        Vector3 restUp = Vector3::UNIT_Y;
        if (ar_main_camera_node_pos >= 0 && ar_main_camera_node_pos < ar_num_nodes &&
            ar_main_camera_node_dir >= 0 && ar_main_camera_node_dir < ar_num_nodes &&
            ar_main_camera_node_roll >= 0 && ar_main_camera_node_roll < ar_num_nodes)
        {
            const Vector3& p0 = ar_initial_node_positions[ar_main_camera_node_pos];
            const Vector3& pD = ar_initial_node_positions[ar_main_camera_node_dir];
            const Vector3& pR = ar_initial_node_positions[ar_main_camera_node_roll];
            restFwd = (p0 - pD);
            restUp = ar_camera_up_sign * restFwd.crossProduct(p0 - pR);
        }
        Matrix3 restBasis = BuildOrthonormalFrame(restFwd, restUp);
        m_net_rest_inv_basis = Matrix3(
            restBasis.m[0][0], restBasis.m[1][0], restBasis.m[2][0],
            restBasis.m[0][1], restBasis.m[1][1], restBasis.m[2][1],
            restBasis.m[0][2], restBasis.m[1][2], restBasis.m[2][2]);
        m_net_rest_basis_ready = true;
    }
}

void Actor::SetNetworked(bool networked)
{
    if (networked)
    {
        ar_state = ActorState::NETWORKED_OK;
        m_net_snapshots.clear();
        m_net_last_local_nodes.clear();
        m_net_last_damaged_bits.clear();
        m_net_clock_synced = false;
        m_net_proxy_mode = false;
        m_net_peer_paused = false;
        BuildNetworkNodeTable();
    }
    else
    {
        ar_state = ActorState::LOCAL_SIMULATED;
        m_net_snapshots.clear();
        m_net_last_local_nodes.clear();
        m_net_last_damaged_bits.clear();
        m_net_clock_synced = false;
        m_net_proxy_mode = false;
        m_net_peer_paused = false;
    }
}

int Actor::GetNetNonTyreNodeCount() const
{
    if (m_net_non_tyre_nodes.empty() && ar_num_nodes > 0)
    {
        m_net_non_tyre_nodes.reserve(ar_num_nodes);
        for (int i = 0; i < ar_num_nodes; ++i)
            if (!ar_nodes[i].nd_tyre_node)
                m_net_non_tyre_nodes.push_back(i);
    }
    return static_cast<int>(m_net_non_tyre_nodes.size());
}

std::vector<uint8_t> Actor::PackNetworkState(uint32_t timestampMs, bool compact, bool paused) const
{
    std::vector<uint8_t> out;
    if (ar_num_nodes <= 0 || !ar_nodes) return out;

    const int nBody = GetNetNonTyreNodeCount();
    const int nWheels = ar_num_wheels;
    if (nBody <= 0) return out;

    const size_t dmgBytes = compact ? 0u : static_cast<size_t>((nBody + 7) / 8);
    const size_t nodeBytes = compact
        ? 0u
        : (sizeof(float) * 3 + static_cast<size_t>(std::max(0, nBody - 1)) * 3 * sizeof(uint16_t));
    const size_t totalSize =
        sizeof(NetStateHeader) +
        nodeBytes +
        static_cast<size_t>(nWheels) * sizeof(float) +
        dmgBytes;
    out.resize(totalSize, 0);

    NetStateHeader hdr{};
    hdr.magic = compact ? ROR_NET_MAGIC_COMPACT : ROR_NET_MAGIC;
    hdr.timestamp_ms = timestampMs;
    hdr.non_tyre_count = static_cast<uint16_t>(nBody);
    hdr.wheel_count = static_cast<uint16_t>(nWheels);

    const Vector3 ctr = GetOrbitCenter();
    const Vector3 fwd = GetDirection();
    const Vector3 up = GetUp();
    hdr.center_pos[0] = ctr.x; hdr.center_pos[1] = ctr.y; hdr.center_pos[2] = ctr.z;
    hdr.forward_dir[0] = fwd.x; hdr.forward_dir[1] = fwd.y; hdr.forward_dir[2] = fwd.z;
    hdr.up_dir[0] = up.x; hdr.up_dir[1] = up.y; hdr.up_dir[2] = up.z;

    hdr.rpm = ar_engine ? ar_engine->getRPM() : 0.0f;
    hdr.throttle = ar_engine ? ar_engine->getAcc() : 0.0f;
    hdr.brake = ar_brake;
    hdr.steer = ar_hydro_dir_state;
    hdr.wheel_speed = ar_wheel_speed;
    hdr.gear = static_cast<int16_t>(ar_engine ? ar_engine->getGear() : 0);

    uint16_t flags = 0;
    if (ar_engine && ar_engine->isRunning()) flags |= NF_ENGINE_RUN;
    if (ar_engine && ar_engine->hasContact()) flags |= NF_ENGINE_CONT;
    if (ar_parking_brake) flags |= NF_PBRAKE;
    if (ar_headlights_on) flags |= NF_HEADLIGHTS;
    if (ar_brake > 0.05f) flags |= NF_BRAKING;
    if (hdr.gear < 0) flags |= NF_REVERSE;
    if (ar_blinker_mode == 1) flags |= NF_BLINK_LEFT;
    else if (ar_blinker_mode == 2) flags |= NF_BLINK_RIGHT;
    else if (ar_blinker_mode == 3) flags |= NF_BLINK_WARN;
    if (ar_cparticles_active) flags |= NF_CPARTICLES;
    if (ar_headlight_mode >= 2) flags |= NF_HIGHBEAM;
    if (ar_fog_lights_on) flags |= NF_FOGLIGHTS;
    if (ar_beacons_on) flags |= NF_BEACONS;
    if (ar_battery_dead) flags |= NF_BATTERY_DEAD;
    if (paused) flags |= NF_PAUSED;
    hdr.flags = flags;

    uint8_t* ptr = out.data();
    std::memcpy(ptr, &hdr, sizeof(hdr));
    ptr += sizeof(hdr);

    if (!compact)
    {
        const Vector3 refPos = ar_nodes[m_net_non_tyre_nodes[0]].AbsPosition;
        float rp[3] = {refPos.x, refPos.y, refPos.z};
        std::memcpy(ptr, rp, sizeof(rp));
        ptr += sizeof(rp);

        for (int i = 1; i < nBody; ++i)
        {
            const Vector3 rel = ar_nodes[m_net_non_tyre_nodes[i]].AbsPosition - refPos;
            uint16_t h[3] = {FloatToHalf(rel.x), FloatToHalf(rel.y), FloatToHalf(rel.z)};
            std::memcpy(ptr, h, sizeof(h));
            ptr += sizeof(h);
        }
    }

    for (int w = 0; w < nWheels; ++w)
    {
        float wrp = ar_wheels[w].wh_net_rp;
        std::memcpy(ptr, &wrp, sizeof(float));
        ptr += sizeof(float);
    }

    if (!compact)
    {
        for (int i = 0; i < nBody; ++i)
        {
            if (ar_nodes[m_net_non_tyre_nodes[i]].nd_damaged)
                ptr[i >> 3] |= static_cast<uint8_t>(1u << (i & 7));
        }
    }

    // Optional tagged command-progress trailer ("CM" + count + u8[count]) for MP door/crane/prop sync
    if (!ar_command_pairs.empty())
    {
        const uint8_t nCmd = static_cast<uint8_t>(std::min<size_t>(32, ar_command_pairs.size()));
        const size_t baseOff = out.size();
        out.resize(baseOff + 3 + nCmd);
        out[baseOff + 0] = 0x43; // 'C'
        out[baseOff + 1] = 0x4D; // 'M'
        out[baseOff + 2] = nCmd;
        for (uint8_t ci = 0; ci < nCmd; ++ci)
        {
            const float prog = Math::Clamp(ComputeCommandPairProgress(ar_command_pairs[ci]), 0.0f, 1.0f);
            out[baseOff + 3 + ci] = static_cast<uint8_t>(std::lround(prog * 255.0f));
        }
    }

    // Optional tagged damage/fluid/temp/fire/seizure trailer ("DM" + 10 u8s, backward-compatible with 8/10-byte readers)
    if (ar_engine_damage > 0.01f || ar_radiator_damage > 0.01f || ar_fuel_tank_damage > 0.01f ||
        ar_oil_level < 0.99f || ar_coolant_level < 0.99f || ar_fuel_level < 0.99f ||
        ar_coolant_leak_flow > 0.005f || ar_thermal_wear > 0.01f || ar_engine_seized ||
        ar_fire_intensity > 0.01f || ar_exploded || ar_engine_temp_c >= 100.0f)
    {
        const size_t baseOff = out.size();
        out.resize(baseOff + 12);
        out[baseOff + 0] = 0x44; // 'D'
        out[baseOff + 1] = 0x4D; // 'M'
        out[baseOff + 2] = static_cast<uint8_t>(std::lround(Math::Clamp(ar_engine_damage, 0.0f, 1.0f) * 255.0f));
        out[baseOff + 3] = static_cast<uint8_t>(std::lround(Math::Clamp(ar_radiator_damage, 0.0f, 1.0f) * 255.0f));
        out[baseOff + 4] = static_cast<uint8_t>(std::lround(Math::Clamp(ar_fuel_tank_damage, 0.0f, 1.0f) * 255.0f));
        out[baseOff + 5] = static_cast<uint8_t>(std::lround(Math::Clamp(ar_oil_level, 0.0f, 1.0f) * 255.0f));
        out[baseOff + 6] = static_cast<uint8_t>(std::lround(Math::Clamp(ar_coolant_level, 0.0f, 1.0f) * 255.0f));
        out[baseOff + 7] = static_cast<uint8_t>(std::lround(Math::Clamp(ar_fuel_level, 0.0f, 1.0f) * 255.0f));
        out[baseOff + 8] = static_cast<uint8_t>(std::lround(Math::Clamp(ar_engine_temp_c, 0.0f, 200.0f)));
        const uint8_t fi = static_cast<uint8_t>(std::lround(Math::Clamp(ar_fire_intensity, 0.0f, 1.0f) * 31.0f)) & 0x1Fu;
        const uint8_t fz = (ar_fire_zone & 0x03u) << 5;
        const uint8_t fx = ar_exploded ? 0x80u : 0x00u;
        out[baseOff + 9] = static_cast<uint8_t>(fi | fz | fx);
        out[baseOff + 10] = static_cast<uint8_t>(std::lround(Math::Clamp(ar_coolant_leak_flow, 0.0f, 1.0f) * 255.0f));
        const uint8_t tw6 = static_cast<uint8_t>(std::lround(Math::Clamp(ar_thermal_wear, 0.0f, 1.0f) * 63.0f)) & 0x3Fu;
        const uint8_t sf = (ar_engine_seized ? 0x01u : 0x00u) | (ar_oil_pressure_low ? 0x02u : 0x00u) | static_cast<uint8_t>(tw6 << 2);
        out[baseOff + 11] = sf;
    }

    // Optional tagged brake-rotor temperature trailer ("BK" + count + u8[count]) when any rotor glows (>= 160 C).
    // Older peers stop reading after "DM" and safely ignore trailing bytes.
    if (nWheels > 0 && GetMaxBrakeTempC() >= 160.0f)
    {
        const uint8_t nBk = static_cast<uint8_t>(std::min<int>(16, nWheels));
        const size_t baseOff = out.size();
        out.resize(baseOff + 3 + nBk);
        out[baseOff + 0] = 0x42; // 'B'
        out[baseOff + 1] = 0x4B; // 'K'
        out[baseOff + 2] = nBk;
        for (uint8_t wi = 0; wi < nBk; ++wi)
        {
            const float enc = Math::Clamp((ar_wheels[wi].wh_brake_temp_c - 20.0f) * 0.25f, 0.0f, 255.0f);
            out[baseOff + 3 + wi] = static_cast<uint8_t>(std::lround(enc));
        }
    }

    return out;
}

bool Actor::PushNetworkState(const uint8_t* data, size_t size, double localNowMs)
{
    if (!data || size < sizeof(NetStateHeader) || ar_num_nodes <= 0 || !ar_nodes)
        return false;

    if (m_net_non_tyre_nodes.empty())
        BuildNetworkNodeTable();

    NetStateHeader hdr{};
    std::memcpy(&hdr, data, sizeof(hdr));
    const bool isCompact = (hdr.magic == ROR_NET_MAGIC_COMPACT);
    if (hdr.magic != ROR_NET_MAGIC && !isCompact)
        return false;

    NetSnapshot snap;
    snap.recv_ms = localNowMs;
    snap.sender_ms = hdr.timestamp_ms;
    snap.center_pos = Vector3(hdr.center_pos[0], hdr.center_pos[1], hdr.center_pos[2]);
    snap.forward_dir = Vector3(hdr.forward_dir[0], hdr.forward_dir[1], hdr.forward_dir[2]);
    snap.up_dir = Vector3(hdr.up_dir[0], hdr.up_dir[1], hdr.up_dir[2]);
    snap.rpm = hdr.rpm;
    snap.throttle = hdr.throttle;
    snap.brake = hdr.brake;
    snap.steer = hdr.steer;
    snap.wheel_speed = hdr.wheel_speed;
    snap.gear = hdr.gear;
    snap.flags = hdr.flags;

    const int nBody = static_cast<int>(m_net_non_tyre_nodes.size());
    const size_t expectedFullSize =
        sizeof(NetStateHeader) +
        sizeof(float) * 3 +
        static_cast<size_t>(std::max(0, nBody - 1)) * 3 * sizeof(uint16_t) +
        static_cast<size_t>(ar_num_wheels) * sizeof(float) +
        static_cast<size_t>((nBody + 7) / 8);
    const size_t expectedCompactSize =
        sizeof(NetStateHeader) +
        static_cast<size_t>(ar_num_wheels) * sizeof(float);

    auto readTrailers = [&](const uint8_t* ptr)
    {
        size_t consumed = static_cast<size_t>(ptr - data);
        if (size >= consumed + 3 && ptr[0] == 0x43 && ptr[1] == 0x4D)
        {
            const uint8_t nCmd = ptr[2];
            if (size >= consumed + 3 + nCmd)
            {
                snap.cmd_progress.assign(ptr + 3, ptr + 3 + nCmd);
                ptr += 3 + nCmd;
                consumed = static_cast<size_t>(ptr - data);
            }
        }
        if (size >= consumed + 8 && ptr[0] == 0x44 && ptr[1] == 0x4D)
        {
            snap.has_damage_state = true;
            snap.eng_dmg = ptr[2];
            snap.rad_dmg = ptr[3];
            snap.fuel_dmg = ptr[4];
            snap.oil_lvl = ptr[5];
            snap.coolant_lvl = ptr[6];
            snap.fuel_lvl = ptr[7];
            size_t dmLen = 8;
            if (size >= consumed + 10)
            {
                snap.temp_u8 = ptr[8];
                snap.fire_u8 = ptr[9];
                dmLen = 10;
            }
            if (size >= consumed + 12)
            {
                snap.has_ext_damage_state = true;
                snap.coolant_flow_u8 = ptr[10];
                snap.state_flags_u8 = ptr[11];
                dmLen = 12;
            }
            ptr += dmLen;
            consumed = static_cast<size_t>(ptr - data);
        }
        if (size >= consumed + 3 && ptr[0] == 0x42 && ptr[1] == 0x4B)
        {
            const uint8_t nBk = ptr[2];
            if (size >= consumed + 3 + nBk)
            {
                snap.brake_temps.assign(ptr + 3, ptr + 3 + nBk);
                ptr += 3 + nBk;
                consumed = static_cast<size_t>(ptr - data);
            }
        }
    };

    if (!isCompact && hdr.non_tyre_count == nBody && hdr.wheel_count == ar_num_wheels && size >= expectedFullSize)
    {
        snap.is_proxy = false;
        m_net_proxy_mode = false;
        const uint8_t* ptr = data + sizeof(NetStateHeader);
        float rp[3];
        std::memcpy(rp, ptr, sizeof(rp));
        ptr += sizeof(rp);
        const Vector3 refPos(rp[0], rp[1], rp[2]);

        snap.node_pos.resize(nBody);
        snap.node_pos[0] = refPos;
        for (int i = 1; i < nBody; ++i)
        {
            uint16_t h[3];
            std::memcpy(h, ptr, sizeof(h));
            ptr += sizeof(h);
            snap.node_pos[i] = refPos + Vector3(HalfToFloat(h[0]), HalfToFloat(h[1]), HalfToFloat(h[2]));
        }

        // Cache deformed soft-body shape in chassis local frame so subsequent ROR2 compact frames
        // preserve every dent and scratch at ~100 bytes/packet!
        const Matrix3 basis = BuildOrthonormalFrame(snap.forward_dir, snap.up_dir);
        const Matrix3 invBasis(
            basis.m[0][0], basis.m[1][0], basis.m[2][0],
            basis.m[0][1], basis.m[1][1], basis.m[2][1],
            basis.m[0][2], basis.m[1][2], basis.m[2][2]);
        m_net_last_local_nodes.resize(nBody);
        for (int i = 0; i < nBody; ++i)
            m_net_last_local_nodes[i] = invBasis * (snap.node_pos[i] - snap.center_pos);

        snap.wheel_rp.resize(ar_num_wheels);
        for (int w = 0; w < ar_num_wheels; ++w)
        {
            std::memcpy(&snap.wheel_rp[w], ptr, sizeof(float));
            ptr += sizeof(float);
        }

        const size_t dmgBytes = static_cast<size_t>((nBody + 7) / 8);
        snap.damaged_bits.assign(ptr, ptr + dmgBytes);
        m_net_last_damaged_bits = snap.damaged_bits;
        ptr += dmgBytes;

        readTrailers(ptr);
    }
    else if (isCompact && hdr.non_tyre_count == nBody && hdr.wheel_count == ar_num_wheels && size >= expectedCompactSize)
    {
        const uint8_t* ptr = data + sizeof(NetStateHeader);
        snap.wheel_rp.resize(ar_num_wheels);
        for (int w = 0; w < ar_num_wheels; ++w)
        {
            std::memcpy(&snap.wheel_rp[w], ptr, sizeof(float));
            ptr += sizeof(float);
        }
        readTrailers(ptr);

        if (static_cast<int>(m_net_last_local_nodes.size()) == nBody)
        {
            snap.is_proxy = false;
            m_net_proxy_mode = false;
            const Matrix3 basis = BuildOrthonormalFrame(snap.forward_dir, snap.up_dir);
            snap.node_pos.resize(nBody);
            for (int i = 0; i < nBody; ++i)
                snap.node_pos[i] = snap.center_pos + basis * m_net_last_local_nodes[i];
            snap.damaged_bits = m_net_last_damaged_bits;
        }
        else
        {
            snap.is_proxy = true;
            m_net_proxy_mode = true;
        }
    }
    else
    {
        snap.is_proxy = true;
        m_net_proxy_mode = true;
    }

    if (!m_net_clock_synced)
    {
        m_net_time_offset_ms = static_cast<double>(snap.sender_ms) - localNowMs - 55.0;
        m_net_jitter_ms = 12.0;
        m_net_last_recv_ms = localNowMs;
        m_net_last_sender_ms = snap.sender_ms;
        m_net_clock_synced = true;
    }
    else
    {
        const double arrivalDelta = localNowMs - m_net_last_recv_ms;
        const double senderDelta = static_cast<double>(static_cast<int64_t>(snap.sender_ms) - static_cast<int64_t>(m_net_last_sender_ms));
        if (arrivalDelta > 0.0 && arrivalDelta < 1000.0 && senderDelta > 0.0 && senderDelta < 1000.0)
        {
            const double d = std::fabs(arrivalDelta - senderDelta);
            m_net_jitter_ms += (d - m_net_jitter_ms) * 0.14;
            m_net_jitter_ms = Math::Clamp(m_net_jitter_ms, 5.0, 180.0);
        }
        m_net_last_recv_ms = localNowMs;
        m_net_last_sender_ms = snap.sender_ms;
    }

    if (!m_net_snapshots.empty() && snap.sender_ms <= m_net_snapshots.back().sender_ms)
    {
        if (m_net_snapshots.back().sender_ms - snap.sender_ms < 10000u)
            return true;
        m_net_snapshots.clear();
        m_net_time_offset_ms = static_cast<double>(snap.sender_ms) - localNowMs - 55.0;
    }

    m_net_snapshots.push_back(std::move(snap));
    if (m_net_snapshots.size() > 20)
        m_net_snapshots.erase(m_net_snapshots.begin(), m_net_snapshots.begin() + (m_net_snapshots.size() - 20));
    return true;
}

void Actor::ApplyNetworkWheelsAndState(const NetSnapshot& s1, const NetSnapshot& s2, float t, double dtSec)
{
    const float clampedT = Math::Clamp(t, 0.0f, 1.0f);
    ar_brake = s1.brake + clampedT * (s2.brake - s1.brake);
    ar_hydro_dir_state = s1.steer + clampedT * (s2.steer - s1.steer);
    ar_wheel_speed = s1.wheel_speed + clampedT * (s2.wheel_speed - s1.wheel_speed);
    ar_parking_brake = (s2.flags & NF_PBRAKE) != 0;
    ar_headlights_on = (s2.flags & NF_HEADLIGHTS) != 0;
    ar_headlight_mode = !ar_headlights_on ? 0 : ((s2.flags & NF_HIGHBEAM) != 0 ? 2 : 1);
    ar_fog_lights_on = (s2.flags & NF_FOGLIGHTS) != 0;
    ar_beacons_on = (s2.flags & NF_BEACONS) != 0;
    ar_battery_dead = (s2.flags & NF_BATTERY_DEAD) != 0;
    ar_battery_charge = ar_battery_dead ? 0.0f : 1.0f;
    ar_cparticles_active = (s2.flags & NF_CPARTICLES) != 0;
    m_net_peer_paused = (s2.flags & NF_PAUSED) != 0;
    if (s2.flags & NF_BLINK_WARN) ar_blinker_mode = 3;
    else if (s2.flags & NF_BLINK_LEFT) ar_blinker_mode = 1;
    else if (s2.flags & NF_BLINK_RIGHT) ar_blinker_mode = 2;
    else ar_blinker_mode = 0;

    if (ar_blinker_mode != 0)
    {
        ar_blinker_timer += static_cast<float>(std::max(0.0, dtSec));
        ar_blinker_phase = (std::fmod(ar_blinker_timer, 2.0f * ar_blinker_half_period) < ar_blinker_half_period);
    }
    else
    {
        ar_blinker_timer = 0.0f;
        ar_blinker_phase = false;
    }
    if (ar_beacons_on)
        ar_beacon_timer += static_cast<float>(std::max(0.0, dtSec));
    else
        ar_beacon_timer = 0.0f;
    if (!ar_engine)
    {
        ar_trailer_has_power = !ar_battery_dead;
        ar_trailer_reverse_light = (s2.flags & NF_REVERSE) != 0;
    }
    UpdateDashboardData(static_cast<float>(std::max(0.0, dtSec)));
    UpdateFlareRuntime(static_cast<float>(std::max(0.0, dtSec)));

    if (ar_engine)
    {
        const float rpm = s1.rpm + clampedT * (s2.rpm - s1.rpm);
        const float thr = s1.throttle + clampedT * (s2.throttle - s1.throttle);
        ar_engine->pushNetworkState(
            rpm, thr, s2.gear,
            (s2.flags & NF_ENGINE_RUN) != 0,
            (s2.flags & NF_ENGINE_CONT) != 0);
    }

    // Apply synchronized engine/radiator/fuel damage, fluid levels, temp & fire/explosion on remote peer!
    if (s2.has_damage_state)
    {
        ar_engine_damage = static_cast<float>(s2.eng_dmg) / 255.0f;
        ar_radiator_damage = static_cast<float>(s2.rad_dmg) / 255.0f;
        ar_fuel_tank_damage = static_cast<float>(s2.fuel_dmg) / 255.0f;
        ar_oil_level = static_cast<float>(s2.oil_lvl) / 255.0f;
        ar_coolant_level = static_cast<float>(s2.coolant_lvl) / 255.0f;
        ar_fuel_level = static_cast<float>(s2.fuel_lvl) / 255.0f;
        ar_engine_temp_c = static_cast<float>(s2.temp_u8);
        ar_fire_intensity = static_cast<float>(s2.fire_u8 & 0x1Fu) / 31.0f;
        ar_fire_zone = static_cast<uint8_t>((s2.fire_u8 >> 5) & 0x03u);
        const bool nowExploded = (s2.fire_u8 & 0x80u) != 0;
        if (nowExploded && !ar_exploded)
        {
            ar_explosion_events.push_back(ExplosionEvent{GetFuelTankPosition(), 6.0f});
        }
        ar_exploded = nowExploded;
        if (s2.has_ext_damage_state)
        {
            ar_coolant_leak_flow = static_cast<float>(s2.coolant_flow_u8) / 255.0f;
            ar_engine_seized = (s2.state_flags_u8 & 0x01u) != 0;
            ar_oil_pressure_low = (s2.state_flags_u8 & 0x02u) != 0;
            ar_thermal_wear = static_cast<float>((s2.state_flags_u8 >> 2) & 0x3Fu) / 63.0f;
        }
        else
        {
            const float thresh = s_thermal_cfg.rad_damage_leak_thresh;
            ar_coolant_leak_flow = (ar_radiator_damage > thresh && ar_coolant_level > 0.002f)
                ? Math::Clamp((ar_radiator_damage - thresh) / std::max(0.05f, 1.0f - thresh), 0.05f, 1.0f)
                : 0.0f;
            ar_oil_pressure_low = (ar_oil_level < 0.28f) || (ar_engine_damage > 0.62f);
            ar_engine_seized = ar_exploded || (ar_engine_damage >= 0.78f);
        }
        if (ar_engine)
        {
            const bool dead = ar_exploded || ar_engine_seized || (ar_engine_damage >= 0.78f || ar_fuel_level <= 0.005f ||
                               (ar_oil_level <= 0.005f && ar_engine_damage > 0.25f));
            ar_engine->setEngineDestroyed(dead);
        }
    }
    else
    {
        ar_engine_damage = 0.0f;
        ar_radiator_damage = 0.0f;
        ar_fuel_tank_damage = 0.0f;
        ar_oil_level = 1.0f;
        ar_coolant_level = 1.0f;
        ar_fuel_level = 1.0f;
        ar_engine_temp_c = s_thermal_cfg.normal_temp_c;
        ar_coolant_leak_flow = 0.0f;
        ar_coolant_pressure = 0.0f;
        ar_thermal_wear = 0.0f;
        ar_fire_intensity = 0.0f;
        ar_fire_zone = 0;
        ar_exploded = false;
        ar_engine_seized = false;
        ar_oil_pressure_low = false;
        if (ar_engine)
            ar_engine->setEngineDestroyed(false);
    }

    // Apply synchronized brake rotor temperatures ("BK" trailer) so glowing brakes appear on remote peers
    if (!s2.brake_temps.empty())
    {
        const int nBk = std::min(ar_num_wheels, static_cast<int>(s2.brake_temps.size()));
        for (int wi = 0; wi < nBk; ++wi)
        {
            const float t2 = 20.0f + static_cast<float>(s2.brake_temps[wi]) * 4.0f;
            const float t1 = (wi < static_cast<int>(s1.brake_temps.size()))
                ? (20.0f + static_cast<float>(s1.brake_temps[wi]) * 4.0f)
                : t2;
            ar_wheels[wi].wh_brake_temp_c = t1 + clampedT * (t2 - t1);
        }
    }
    else
    {
        for (int wi = 0; wi < ar_num_wheels; ++wi)
        {
            if (ar_wheels[wi].wh_brake_temp_c > 25.0f)
                ar_wheels[wi].wh_brake_temp_c = std::max(22.0f, ar_wheels[wi].wh_brake_temp_c - static_cast<float>(std::max(0.0, dtSec)) * 60.0f);
        }
    }

    // Apply synchronized command-pair progress (doors, hatches, cranes, hydraulics) on remote peer
    if (!s2.cmd_progress.empty() && !ar_command_pairs.empty())
    {
        const size_t nCmd = std::min(ar_command_pairs.size(), s2.cmd_progress.size());
        m_net_cmd_progress.resize(nCmd, 0.0f);
        for (size_t ci = 0; ci < nCmd; ++ci)
        {
            const float p2 = static_cast<float>(s2.cmd_progress[ci]) / 255.0f;
            const float p1 = (ci < s1.cmd_progress.size()) ? (static_cast<float>(s1.cmd_progress[ci]) / 255.0f) : p2;
            const float p = p1 + clampedT * (p2 - p1);
            m_net_cmd_progress[ci] = p;
            const auto& cp = ar_command_pairs[ci];
            if (cp.isRotator && cp.rotatorIndex >= 0 && cp.rotatorIndex < ar_num_rotators)
            {
                ar_rotators[cp.rotatorIndex].angle = (p - 0.5f) * 6.2831853f;
            }
            else
            {
                for (const auto& br : cp.beamRefs)
                {
                    if (br.beamIdx >= 0 && br.beamIdx < ar_num_beams)
                    {
                        auto& b = ar_beams[br.beamIdx];
                        const float span = std::max(0.001f, br.longBound - br.shortBound);
                        const float ratio = br.swapped ? (br.longBound - p * span) : (br.shortBound + p * span);
                        b.L = b.refL * ratio;
                    }
                }
            }
        }
    }
}

void Actor::UpdateNetworkInterpolation(double localNowMs)
{
    if (ar_state != ActorState::NETWORKED_OK || ar_num_nodes <= 0 || !ar_nodes || m_net_snapshots.empty())
        return;

    const double frameDtSec = (m_net_last_interp_ms > 0.0)
        ? Math::Clamp((localNowMs - m_net_last_interp_ms) * 0.001, 0.0, 0.1)
        : 0.016;
    m_net_last_interp_ms = localNowMs;

    size_t idx = 0;
    float tratio = 0.0f;
    if (m_net_snapshots.size() >= 2)
    {
        double renderTime = localNowMs + m_net_time_offset_ms;
        const double firstT = static_cast<double>(m_net_snapshots.front().sender_ms);
        const double lastT = static_cast<double>(m_net_snapshots.back().sender_ms);

        const double targetDelay = Math::Clamp(24.0 + m_net_jitter_ms * 1.35, 24.0, 180.0);
        const double targetRenderTime = lastT - targetDelay;
        const double err = targetRenderTime - renderTime;
        if (std::fabs(err) > 260.0)
        {
            m_net_time_offset_ms += err;
            renderTime = targetRenderTime;
        }
        else
        {
            m_net_time_offset_ms += err * 0.22;
            renderTime = localNowMs + m_net_time_offset_ms;
        }

        if (renderTime <= firstT)
        {
            idx = 0;
            tratio = 0.0f;
        }
        else if (renderTime >= lastT)
        {
            idx = m_net_snapshots.size() - 2;
            const double span = std::max(1.0, static_cast<double>(m_net_snapshots[idx + 1].sender_ms - m_net_snapshots[idx].sender_ms));
            tratio = static_cast<float>(Math::Clamp((renderTime - static_cast<double>(m_net_snapshots[idx].sender_ms)) / span, 0.0, 1.15));
        }
        else
        {
            for (size_t i = 0; i + 1 < m_net_snapshots.size(); ++i)
            {
                if (static_cast<double>(m_net_snapshots[i + 1].sender_ms) >= renderTime)
                {
                    idx = i;
                    const double span = std::max(1.0, static_cast<double>(m_net_snapshots[i + 1].sender_ms - m_net_snapshots[i].sender_ms));
                    tratio = static_cast<float>((renderTime - static_cast<double>(m_net_snapshots[i].sender_ms)) / span);
                    break;
                }
            }
        }
        if (idx > 2)
        {
            m_net_snapshots.erase(m_net_snapshots.begin(), m_net_snapshots.begin() + (idx - 1));
            idx = 1;
        }
    }

    const NetSnapshot& s1 = m_net_snapshots[idx];
    const NetSnapshot& s2 = (idx + 1 < m_net_snapshots.size()) ? m_net_snapshots[idx + 1] : s1;
    const double segDtSec = std::max(0.01, static_cast<double>(s2.sender_ms - s1.sender_ms) * 0.001);

    if (!s1.is_proxy && !s2.is_proxy &&
        s1.node_pos.size() == m_net_non_tyre_nodes.size() &&
        s2.node_pos.size() == m_net_non_tyre_nodes.size())
    {
        const size_t nBody = m_net_non_tyre_nodes.size();
        // Clamp per-node shape interpolation strictly to [0, 1] so float16 quantization
        // NEVER extrapolates individual nodes outward into stretched spikes on high-ping peers!
        const bool jumped = s1.center_pos.squaredDistance(s2.center_pos) > 625.0f; // >25 m reset/teleport
        const float tShape = jumped ? 1.0f : Math::Clamp(tratio, 0.0f, 1.0f);

        // Compute ONE clean rigid chassis velocity for StepPhysics() continuous 2000 Hz advancement
        // and accurate inter-actor impact speed — eliminates per-node float16 velocity jitter!
        Vector3 bodyVel = jumped ? Vector3::ZERO : (s2.center_pos - s1.center_pos) * static_cast<float>(1.0 / segDtSec);
        const float bvSq = bodyVel.squaredLength();
        if (bvSq < 0.04f) // < 0.2 m/s parked noise floor -> zero drift
            bodyVel = Vector3::ZERO;
        else if (bvSq > 5625.0f) // Clamp to 75 m/s
            bodyVel *= (75.0f / std::sqrt(bvSq));

        // When packets are slightly delayed (tratio > 1.0), translate the whole chassis rigidly
        // by at most 85 ms along bodyVel without ever distorting individual nodes.
        const float extraLeadSec = (!jumped && tratio > 1.0f)
            ? std::min(0.085f, (tratio - 1.0f) * static_cast<float>(segDtSec))
            : 0.0f;
        const Vector3 rigidLead = bodyVel * extraLeadSec;

        for (size_t i = 0; i < nBody; ++i)
        {
            node_t& nd = ar_nodes[m_net_non_tyre_nodes[i]];
            const Vector3& p1 = s1.node_pos[i];
            const Vector3& p2 = s2.node_pos[i];
            nd.AbsPosition = p1 + (p2 - p1) * tShape + rigidLead;
            nd.RelPosition = nd.AbsPosition - ar_origin;
            nd.Velocity = bodyVel;
            if ((i >> 3) < s2.damaged_bits.size())
                nd.nd_damaged = ((s2.damaged_bits[i >> 3] & (1u << (i & 7))) != 0);
        }

        for (int w = 0; w < ar_num_wheels; ++w)
        {
            wheel_t& wh = ar_wheels[w];
            if (!wh.wh_axis_node_0 || !wh.wh_axis_node_1 || wh.wh_num_nodes < 2) continue;
            float rp = (w < static_cast<int>(s1.wheel_rp.size()) && w < static_cast<int>(s2.wheel_rp.size()))
                ? (s1.wheel_rp[w] + tratio * (s2.wheel_rp[w] - s1.wheel_rp[w]))
                : 0.0f;
            wh.wh_net_rp = rp;
            Vector3 axis = wh.wh_axis_node_1->AbsPosition - wh.wh_axis_node_0->AbsPosition;
            if (axis.squaredLength() < 1e-8f) continue;
            axis /= std::sqrt(axis.squaredLength());

            Vector3 ref = (wh.wh_near_attach_node != nullptr)
                ? (wh.wh_near_attach_node->AbsPosition - wh.wh_axis_node_0->AbsPosition)
                : Vector3::UNIT_Y;
            Vector3 ortho = ref - axis * ref.dotProduct(axis);
            if (ortho.squaredLength() < 1e-8f)
                ortho = (std::fabs(axis.y) < 0.9f) ? Vector3::UNIT_Y : Vector3::UNIT_X;
            Vector3 ray = ortho.crossProduct(axis);
            if (ray.squaredLength() < 1e-8f) continue;
            ray = (ray / std::sqrt(ray.squaredLength())) * wh.wh_radius;

            const int numRays = wh.wh_num_nodes / 2;
            const float drp = 6.28318530718f / static_cast<float>(std::max(1, numRays));
            const Vector3& ax0 = wh.wh_axis_node_0->AbsPosition;
            const Vector3& ax1 = wh.wh_axis_node_1->AbsPosition;
            const Vector3& vel0 = wh.wh_axis_node_0->Velocity;
            for (int j = 0; j < numRays; ++j)
            {
                const Vector3 uray = Quaternion(Radian(rp - drp * static_cast<float>(j)), axis) * ray;
                node_t* nOut = wh.wh_nodes[j * 2 + 0];
                node_t* nIn = wh.wh_nodes[j * 2 + 1];
                nOut->AbsPosition = ax0 + uray;
                nOut->RelPosition = nOut->AbsPosition - ar_origin;
                nOut->Velocity = vel0;
                nIn->AbsPosition = ax1 + uray;
                nIn->RelPosition = nIn->AbsPosition - ar_origin;
                nIn->Velocity = vel0;
                if (wh.wh_num_rim_nodes == wh.wh_num_nodes && wh.wh_rim_nodes[j * 2 + 0] && wh.wh_rim_nodes[j * 2 + 1])
                {
                    const float rimScale = (wh.wh_radius > 1e-4f && wh.wh_rim_radius > 1e-4f) ? (wh.wh_rim_radius / wh.wh_radius) : 0.6f;
                    const Vector3 rray = uray * rimScale;
                    node_t* rOut = wh.wh_rim_nodes[j * 2 + 0];
                    node_t* rIn = wh.wh_rim_nodes[j * 2 + 1];
                    rOut->AbsPosition = ax0 + rray;
                    rOut->RelPosition = rOut->AbsPosition - ar_origin;
                    rOut->Velocity = vel0;
                    rIn->AbsPosition = ax1 + rray;
                    rIn->RelPosition = rIn->AbsPosition - ar_origin;
                    rIn->Velocity = vel0;
                }
            }
        }
    }
    else
    {
        if (!m_net_rest_basis_ready) BuildNetworkNodeTable();
        const bool jumped = s1.center_pos.squaredDistance(s2.center_pos) > 625.0f;
        const float tClamp = jumped ? 1.0f : Math::Clamp(tratio, 0.0f, 1.0f);
        Vector3 vel = jumped ? Vector3::ZERO : (s2.center_pos - s1.center_pos) * static_cast<float>(1.0 / segDtSec);
        const float vSq = vel.squaredLength();
        if (vSq < 0.04f)
            vel = Vector3::ZERO;
        else if (vSq > 5625.0f)
            vel *= (75.0f / std::sqrt(vSq));
        const float extraLeadSec = (!jumped && tratio > 1.0f)
            ? std::min(0.055f, (tratio - 1.0f) * static_cast<float>(segDtSec))
            : 0.0f;
        const Vector3 ctr = s1.center_pos + (s2.center_pos - s1.center_pos) * tClamp + vel * extraLeadSec;
        const Vector3 fwd = s1.forward_dir + (s2.forward_dir - s1.forward_dir) * tClamp;
        const Vector3 up = s1.up_dir + (s2.up_dir - s1.up_dir) * tClamp;
        const Matrix3 tb = BuildOrthonormalFrame(fwd, up);
        const Matrix3& rb = m_net_rest_inv_basis;
        Matrix3 rot;
        for (int r = 0; r < 3; ++r)
            for (int c = 0; c < 3; ++c)
                rot.m[r][c] = tb.m[r][0] * rb.m[0][c] + tb.m[r][1] * rb.m[1][c] + tb.m[r][2] * rb.m[2][c];

        for (int i = 0; i < ar_num_nodes; ++i)
        {
            if (i >= static_cast<int>(ar_initial_node_positions.size())) break;
            ar_nodes[i].AbsPosition = ctr + rot * (ar_initial_node_positions[i] - m_net_rest_center);
            ar_nodes[i].RelPosition = ar_nodes[i].AbsPosition - ar_origin;
            ar_nodes[i].Velocity = vel;
        }
        m_net_proxy_wheel_angle += s2.wheel_speed * static_cast<float>(frameDtSec) * 3.0f;
        for (int w = 0; w < ar_num_wheels; ++w)
            ar_wheels[w].wh_net_rp = m_net_proxy_wheel_angle;
    }

    ApplyNetworkWheelsAndState(s1, s2, tratio, frameDtSec);
    UpdateBoundingBoxes();
    CalculateAveragePosition();
}

bool Actor::ApplyRemoteImpactImpulse(const Vector3& worldPos, const Vector3& impulseWorld, float impactSpeed, float attackerMass)
{
    if (ar_state != ActorState::LOCAL_SIMULATED || !ar_nodes || ar_num_nodes <= 0)
        return false;
    if (!std::isfinite(worldPos.x) || !std::isfinite(worldPos.y) || !std::isfinite(worldPos.z) ||
        !std::isfinite(impulseWorld.x) || !std::isfinite(impulseWorld.y) || !std::isfinite(impulseWorld.z) ||
        !std::isfinite(impactSpeed) || !std::isfinite(attackerMass))
        return false;

    const float impMagRaw = impulseWorld.length();
    if (impMagRaw < 50.0f || impactSpeed < 1.5f)
        return false;

    const float clampedSpeed = Math::Clamp(impactSpeed, 1.5f, 45.0f);
    const float myMass = std::max(350.0f, ar_total_mass > 100.0f ? ar_total_mass : 1500.0f);
    const float attMass = Math::Clamp(attackerMass, 250.0f, 35000.0f);
    const float reducedMass = (attMass * myMass) / (attMass + myMass);
    const float maxPhysImp = std::min(160000.0f, std::max(myMass * 14.0f, reducedMass * clampedSpeed * 1.45f));
    const float impMag = std::min(impMagRaw, maxPhysImp);
    const Vector3 impDir = impulseWorld / impMagRaw;

    int nearestIdx = -1;
    float nearestDistSq = 1e30f;
    for (int i = 0; i < ar_num_nodes; ++i)
    {
        const node_t& n = ar_nodes[i];
        if (n.nd_cinecam_node || n.nd_immovable) continue;
        const float d2 = n.AbsPosition.squaredDistance(worldPos);
        if (d2 < nearestDistSq)
        {
            nearestDistSq = d2;
            nearestIdx = i;
        }
    }
    if (nearestIdx < 0 || nearestDistSq > 20.25f)
        return false;

    const Vector3 hitCenter = (nearestDistSq > 0.09f) ? ar_nodes[nearestIdx].AbsPosition : worldPos;
    const float deformRadius = 1.35f;
    const float invRadius = 1.0f / deformRadius;

    float localMassWeightSum = 0.0f;
    float totalDynMass = 0.0f;
    for (int i = 0; i < ar_num_nodes; ++i)
    {
        const node_t& n = ar_nodes[i];
        if (n.nd_immovable || n.nd_cinecam_node) continue;
        const float nm = std::max(5.0f, n.mass);
        totalDynMass += nm;
        const float d = n.AbsPosition.distance(hitCenter);
        if (d < deformRadius)
        {
            const float u = 1.0f - d * invRadius;
            localMassWeightSum += nm * u * u;
        }
    }
    if (totalDynMass < 10.0f)
        return false;

    const float bodyDvMag = std::min(10.0f, (impMag * 0.38f) / totalDynMass);
    const Vector3 bodyDv = impDir * bodyDvMag;
    const float massRatio = Math::Clamp(attMass / (attMass + myMass), 0.25f, 0.85f);
    const float targetLocalPeakDv = Math::Clamp(
        std::max(clampedSpeed * massRatio * 1.35f, (localMassWeightSum > 1.0f ? (impMag * 0.62f) / localMassWeightSum : 0.0f)),
        2.0f,
        17.5f);

    for (int i = 0; i < ar_num_nodes; ++i)
    {
        node_t& n = ar_nodes[i];
        if (n.nd_immovable || n.nd_cinecam_node) continue;
        Vector3 dv = bodyDv;
        const float d = n.AbsPosition.distance(hitCenter);
        if (d < deformRadius)
        {
            const float u = 1.0f - d * invRadius;
            const float w = u * u;
            dv += impDir * (targetLocalPeakDv * w);
            if (w > 0.20f && clampedSpeed > 3.5f)
                n.nd_damaged = true;
        }
        n.Velocity += dv;
    }

    return true;
}
