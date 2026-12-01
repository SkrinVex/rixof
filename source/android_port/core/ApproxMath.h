/*
    This source file is part of Rigs of Rods
    Copyright 2009 Lefteris Stamatogiannakis

    Rigs of Rods is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License version 3, as
    published by the Free Software Foundation.
*/

#pragma once

#include "OgreMathCompat.h"
#include <cmath>
#include <cstdint>
#include <cstring>
#if defined(__aarch64__)
#include <arm_neon.h>
#elif defined(__SSE__)
#include <xmmintrin.h>
#endif

static thread_local uint32_t mirand = 1u;

inline float frand()
{
    mirand *= 16807u;
    uint32_t a = (mirand & 0x007fffffu) | 0x40000000u;
    float f = 0.0f;
    std::memcpy(&f, &a, sizeof(float));
    return (f - 2.0f) * 0.5f;
}

inline float frand_02()
{
    mirand *= 16807u;
    uint32_t a = (mirand & 0x007fffffu) | 0x40000000u;
    float f = 0.0f;
    std::memcpy(&f, &a, sizeof(float));
    return f - 2.0f;
}

inline float frand_11()
{
    mirand *= 16807u;
    uint32_t a = (mirand & 0x007fffffu) | 0x40000000u;
    float f = 0.0f;
    std::memcpy(&f, &a, sizeof(float));
    return f - 3.0f;
}

// Bit-level approximations using strict-aliasing-safe std::memcpy
inline float approx_exp(const float x)
{
    if (x < -15.0f)
        return 0.f;
    else if (x > 88.0f)
        return 1e38f;
    else
    {
        int32_t i = static_cast<int32_t>(12102203.0f * x + 1064652319.0f);
        float out = 0.0f;
        std::memcpy(&out, &i, sizeof(float));
        return out;
    }
}

inline float approx_pow2(const float x)
{
    int32_t i = static_cast<int32_t>(8388608.0f * x + 1065353216.0f);
    float out = 0.0f;
    std::memcpy(&out, &i, sizeof(float));
    return out;
}

inline float approx_pow(const float x, const float y)
{
    if (x <= 0.0f) return 0.0f;
    int32_t ix = 0;
    std::memcpy(&ix, &x, sizeof(int32_t));
    int32_t i = static_cast<int32_t>(y * (ix - 1065353216) + 1065353216);
    float out = 0.0f;
    std::memcpy(&out, &i, sizeof(float));
    return out;
}

inline float approx_sqrt(const float y)
{
    return (y <= 0.0f) ? 0.0f : std::sqrt(y);
}

inline float approx_invSqrt(const float y)
{
    if (y <= 1e-20f) return 1e10f;
#if defined(__aarch64__)
    const float est = vrsqrtes_f32(y);
    return est * vrsqrtss_f32(y * est, est);
#elif defined(__SSE__)
    return _mm_cvtss_f32(_mm_rsqrt_ss(_mm_set_ss(y)));
#else
    return 1.0f / std::sqrt(y);
#endif
}

inline float fast_invSqrt(const float v)
{
    if (v <= 1e-20f) return 1e10f;
#if defined(__aarch64__)
    // Pure FP-register ARM64 hardware frsqrte + frsqrts Newton step (zero int<->float domain stall!)
    const float est = vrsqrtes_f32(v);
    return est * vrsqrtss_f32(v * est, est);
#elif defined(__SSE__)
    const float est = _mm_cvtss_f32(_mm_rsqrt_ss(_mm_set_ss(v)));
    return est * (1.5f - (0.5f * v * est * est));
#else
    return 1.0f / std::sqrt(v);
#endif
}

inline float fast_sqrt(const float x)
{
    return (x <= 0.0f) ? 0.0f : std::sqrt(x);
}

inline float sign(const float x)
{
    return (x > 0.0f) ? 1.0f : (x < 0.0f) ? -1.0f : 0.0f;
}

inline Ogre::Vector3 approx_normalise(Ogre::Vector3 v)
{
    return v * approx_invSqrt(v.squaredLength());
}

inline Ogre::Vector3 fast_normalise(Ogre::Vector3 v)
{
    return v * fast_invSqrt(v.squaredLength());
}

inline float approx_length(Ogre::Vector3 v)
{
    return approx_sqrt(v.squaredLength());
}

inline float fast_length(Ogre::Vector3 v)
{
    return fast_sqrt(v.squaredLength());
}
