/*
    This source file is part of Rigs of Rods
    Copyright 2009 Lefteris Stamatogiannakis

    Rigs of Rods is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License version 3, as
    published by the Free Software Foundation.
*/

#pragma once

#include "OgreMathCompat.h"
#include <cstdint>
#include <cstring>

static int mirand = 1;

inline float frand()
{
    mirand *= 16807;
    uint32_t a = (static_cast<uint32_t>(mirand) & 0x007fffff) | 0x40000000;
    float f = 0.0f;
    std::memcpy(&f, &a, sizeof(float));
    return (f - 2.0f) * 0.5f;
}

inline float frand_02()
{
    mirand *= 16807;
    uint32_t a = (static_cast<uint32_t>(mirand) & 0x007fffff) | 0x40000000;
    float f = 0.0f;
    std::memcpy(&f, &a, sizeof(float));
    return f - 2.0f;
}

inline float frand_11()
{
    mirand *= 16807;
    uint32_t a = (static_cast<uint32_t>(mirand) & 0x007fffff) | 0x40000000;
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
    if (y <= 0.0f) return 0.0f;
    int32_t iy = 0;
    std::memcpy(&iy, &y, sizeof(int32_t));
    int32_t i = ((iy - 1065353216) >> 1) + 1065353216;
    float out = 0.0f;
    std::memcpy(&out, &i, sizeof(float));
    return out;
}

inline float approx_invSqrt(const float y)
{
    if (y <= 1e-20f) return 1e10f;
    int32_t iy = 0;
    std::memcpy(&iy, &y, sizeof(int32_t));
    int32_t i = 0x5f3759df - (iy >> 1);
    float out = 0.0f;
    std::memcpy(&out, &i, sizeof(float));
    return out;
}

inline float fast_invSqrt(const float v)
{
    if (v <= 1e-20f) return 1e10f;
    int32_t iy = 0;
    std::memcpy(&iy, &v, sizeof(int32_t));
    int32_t i = 0x5f3759df - (iy >> 1);
    float y = 0.0f;
    std::memcpy(&y, &i, sizeof(float));
    y *= (1.5f - (0.5f * v * y * y));
    return y;
}

inline float fast_sqrt(const float x)
{
    return (x <= 0.0f) ? 0.0f : (x * fast_invSqrt(x));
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
