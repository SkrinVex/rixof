/*
    This source file is part of Rigs of Rods Android Port
    Copyright 2005-2012 Pierre-Michel Ricordel
    Copyright 2007-2012 Thomas Fischer
    Copyright 2013-2024 Petr Ohlidal

    Rigs of Rods is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License version 3, as
    published by the Free Software Foundation.
*/

#pragma once

#include <algorithm>
#include <cctype>
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <limits>
#include <map>
#include <sstream>
#include <string>
#include <vector>

namespace Ogre {

using Real = float;
using String = std::string;
using StringVector = std::vector<std::string>;

inline const String RGN_AUTODETECT = "Autodetect";

class Radian;
class Degree;

class Math
{
public:
    static constexpr Real PI = 3.14159265358979323846f;
    static constexpr Real TWO_PI = 2.0f * PI;
    static constexpr Real HALF_PI = 0.5f * PI;
    static constexpr Real fDeg2Rad = PI / 180.0f;
    static constexpr Real fRad2Deg = 180.0f / PI;

    template <typename T>
    static inline T Clamp(T val, T minval, T maxval)
    {
        return std::max(minval, std::min(maxval, val));
    }

    static inline Real DegreesToRadians(Real degrees) { return degrees * fDeg2Rad; }
    static inline Real RadiansToDegrees(Real radians) { return radians * fRad2Deg; }
    static inline Real Sin(Real r) { return std::sin(r); }
    static inline Real Cos(Real r) { return std::cos(r); }
    static inline Real Sqrt(Real r) { return std::sqrt(r); }
    static inline Real Abs(Real r) { return std::abs(r); }
};

class Degree
{
    Real mDeg = 0.f;
public:
    Degree() = default;
    explicit Degree(Real d) : mDeg(d) {}
    Real valueDegrees() const { return mDeg; }
    Real valueRadians() const { return mDeg * Math::fDeg2Rad; }
};

class Radian
{
    Real mRad = 0.f;
public:
    Radian() = default;
    explicit Radian(Real r) : mRad(r) {}
    Radian(const Degree& d) : mRad(d.valueRadians()) {}
    Real valueRadians() const { return mRad; }
    Real valueDegrees() const { return mRad * Math::fRad2Deg; }
};

class Vector2
{
public:
    Real x = 0.f;
    Real y = 0.f;

    Vector2() = default;
    Vector2(Real fx, Real fy) : x(fx), y(fy) {}
};

class Vector3
{
public:
    Real x = 0.f;
    Real y = 0.f;
    Real z = 0.f;

    Vector3() = default;
    Vector3(Real fx, Real fy, Real fz) : x(fx), y(fy), z(fz) {}
    explicit Vector3(Real scaler) : x(scaler), y(scaler), z(scaler) {}

    Real operator[](size_t i) const { return (&x)[i]; }
    Real& operator[](size_t i) { return (&x)[i]; }

    bool operator==(const Vector3& rk) const { return x == rk.x && y == rk.y && z == rk.z; }
    bool operator!=(const Vector3& rk) const { return !(*this == rk); }
    bool operator<(const Vector3& rhs) const { return x < rhs.x && y < rhs.y && z < rhs.z; }
    bool operator>(const Vector3& rhs) const { return x > rhs.x && y > rhs.y && z > rhs.z; }

    Vector3 operator+(const Vector3& rk) const { return {x + rk.x, y + rk.y, z + rk.z}; }
    Vector3 operator-(const Vector3& rk) const { return {x - rk.x, y - rk.y, z - rk.z}; }
    Vector3 operator-() const { return {-x, -y, -z}; }
    Vector3 operator*(Real s) const { return {x * s, y * s, z * s}; }
    Vector3 operator*(const Vector3& rk) const { return {x * rk.x, y * rk.y, z * rk.z}; }
    Vector3 operator/(Real s) const { Real inv = 1.0f / s; return {x * inv, y * inv, z * inv}; }
    Vector3 operator+(Real s) const { return {x + s, y + s, z + s}; }
    Vector3 operator-(Real s) const { return {x - s, y - s, z - s}; }

    friend Vector3 operator*(Real s, const Vector3& rk) { return {s * rk.x, s * rk.y, s * rk.z}; }

    Vector3& operator+=(const Vector3& rk) { x += rk.x; y += rk.y; z += rk.z; return *this; }
    Vector3& operator-=(const Vector3& rk) { x -= rk.x; y -= rk.y; z -= rk.z; return *this; }
    Vector3& operator+=(Real s) { x += s; y += s; z += s; return *this; }
    Vector3& operator-=(Real s) { x -= s; y -= s; z -= s; return *this; }
    Vector3& operator*=(Real s) { x *= s; y *= s; z *= s; return *this; }
    Vector3& operator/=(Real s) { Real inv = 1.0f / s; x *= inv; y *= inv; z *= inv; return *this; }

    Real squaredLength() const { return x * x + y * y + z * z; }
    Real length() const { return std::sqrt(squaredLength()); }
    Real distance(const Vector3& rhs) const { return (*this - rhs).length(); }
    Real squaredDistance(const Vector3& rhs) const { return (*this - rhs).squaredLength(); }
    Real dotProduct(const Vector3& vec) const { return x * vec.x + y * vec.y + z * vec.z; }
    Vector3 crossProduct(const Vector3& rk) const
    {
        return {
            y * rk.z - z * rk.y,
            z * rk.x - x * rk.z,
            x * rk.y - y * rk.x
        };
    }

    Vector3 midPoint(const Vector3& vec) const
    {
        return {(x + vec.x) * 0.5f, (y + vec.y) * 0.5f, (z + vec.z) * 0.5f};
    }

    Real normalise()
    {
        Real len = std::sqrt(x * x + y * y + z * z);
        if (len > 1e-12f)
        {
            Real inv = 1.0f / len;
            x *= inv;
            y *= inv;
            z *= inv;
        }
        return len;
    }

    Vector3 normalisedCopy() const
    {
        Vector3 ret = *this;
        ret.normalise();
        return ret;
    }

    bool isZeroLength() const
    {
        Real sqlen = (x * x) + (y * y) + (z * z);
        return (sqlen < (1e-06f * 1e-06f));
    }

    void makeFloor(const Vector3& cmp)
    {
        if (cmp.x < x) x = cmp.x;
        if (cmp.y < y) y = cmp.y;
        if (cmp.z < z) z = cmp.z;
    }

    void makeCeil(const Vector3& cmp)
    {
        if (cmp.x > x) x = cmp.x;
        if (cmp.y > y) y = cmp.y;
        if (cmp.z > z) z = cmp.z;
    }

    Vector3 perpendicular() const
    {
        static constexpr Real fSquareZero = 1e-12f;
        Vector3 perp = this->crossProduct(Vector3::UNIT_X);
        if (perp.squaredLength() < fSquareZero)
        {
            perp = this->crossProduct(Vector3::UNIT_Y);
        }
        perp.normalise();
        return perp;
    }

    // Forward declaration implemented after Quaternion
    class Quaternion getRotationTo(const Vector3& dest, const Vector3& fallbackAxis = Vector3::ZERO) const;

    static const Vector3 ZERO;
    static const Vector3 UNIT_X;
    static const Vector3 UNIT_Y;
    static const Vector3 UNIT_Z;
    static const Vector3 NEGATIVE_UNIT_Z;
    static const Vector3 UNIT_SCALE;
};

inline const Vector3 Vector3::ZERO{0.f, 0.f, 0.f};
inline const Vector3 Vector3::UNIT_X{1.f, 0.f, 0.f};
inline const Vector3 Vector3::UNIT_Y{0.f, 1.f, 0.f};
inline const Vector3 Vector3::UNIT_Z{0.f, 0.f, 1.f};
inline const Vector3 Vector3::NEGATIVE_UNIT_Z{0.f, 0.f, -1.f};
inline const Vector3 Vector3::UNIT_SCALE{1.f, 1.f, 1.f};

class Matrix3
{
public:
    Real m[3][3] = {{1,0,0},{0,1,0},{0,0,1}};

    Matrix3() = default;
    Matrix3(Real f00, Real f01, Real f02,
            Real f10, Real f11, Real f12,
            Real f20, Real f21, Real f22)
    {
        m[0][0] = f00; m[0][1] = f01; m[0][2] = f02;
        m[1][0] = f10; m[1][1] = f11; m[1][2] = f12;
        m[2][0] = f20; m[2][1] = f21; m[2][2] = f22;
    }

    void SetColumn(size_t col, const Vector3& vec)
    {
        m[0][col] = vec.x;
        m[1][col] = vec.y;
        m[2][col] = vec.z;
    }

    Vector3 GetColumn(size_t col) const
    {
        return {m[0][col], m[1][col], m[2][col]};
    }

    Vector3 operator*(const Vector3& v) const
    {
        return {
            m[0][0] * v.x + m[0][1] * v.y + m[0][2] * v.z,
            m[1][0] * v.x + m[1][1] * v.y + m[1][2] * v.z,
            m[2][0] * v.x + m[2][1] * v.y + m[2][2] * v.z
        };
    }

    Matrix3 Inverse() const
    {
        Matrix3 inv;
        inv.m[0][0] = m[1][1] * m[2][2] - m[1][2] * m[2][1];
        inv.m[0][1] = m[0][2] * m[2][1] - m[0][1] * m[2][2];
        inv.m[0][2] = m[0][1] * m[1][2] - m[0][2] * m[1][1];
        inv.m[1][0] = m[1][2] * m[2][0] - m[1][0] * m[2][2];
        inv.m[1][1] = m[0][0] * m[2][2] - m[0][2] * m[2][0];
        inv.m[1][2] = m[0][2] * m[1][0] - m[0][0] * m[1][2];
        inv.m[2][0] = m[1][0] * m[2][1] - m[1][1] * m[2][0];
        inv.m[2][1] = m[0][1] * m[2][0] - m[0][0] * m[2][1];
        inv.m[2][2] = m[0][0] * m[1][1] - m[0][1] * m[1][0];

        Real det = m[0][0] * inv.m[0][0] + m[0][1] * inv.m[1][0] + m[0][2] * inv.m[2][0];
        if (std::abs(det) <= 1e-12f)
        {
            return Matrix3();
        }
        Real invDet = 1.0f / det;
        for (int r = 0; r < 3; ++r)
            for (int c = 0; c < 3; ++c)
                inv.m[r][c] *= invDet;
        return inv;
    }
};

class Quaternion
{
public:
    Real w = 1.f;
    Real x = 0.f;
    Real y = 0.f;
    Real z = 0.f;

    Quaternion() = default;
    Quaternion(Real fw, Real fx, Real fy, Real fz) : w(fw), x(fx), y(fy), z(fz) {}
    Quaternion(const Radian& rfAngle, const Vector3& rkAxis) { FromAngleAxis(rfAngle, rkAxis); }
    Quaternion(const Vector3& xAxis, const Vector3& yAxis, const Vector3& zAxis)
    {
        FromAxes(xAxis, yAxis, zAxis);
    }

    void FromAngleAxis(const Radian& rfAngle, const Vector3& rkAxis)
    {
        Real fHalfAngle = 0.5f * rfAngle.valueRadians();
        Real fSin = std::sin(fHalfAngle);
        w = std::cos(fHalfAngle);
        x = fSin * rkAxis.x;
        y = fSin * rkAxis.y;
        z = fSin * rkAxis.z;
    }

    void FromAxes(const Vector3& xAxis, const Vector3& yAxis, const Vector3& zAxis)
    {
        Matrix3 rot(
            xAxis.x, yAxis.x, zAxis.x,
            xAxis.y, yAxis.y, zAxis.y,
            xAxis.z, yAxis.z, zAxis.z);
        Real trace = rot.m[0][0] + rot.m[1][1] + rot.m[2][2];
        if (trace > 0.0f)
        {
            Real root = std::sqrt(trace + 1.0f);
            w = 0.5f * root;
            root = 0.5f / root;
            x = (rot.m[2][1] - rot.m[1][2]) * root;
            y = (rot.m[0][2] - rot.m[2][0]) * root;
            z = (rot.m[1][0] - rot.m[0][1]) * root;
        }
        else
        {
            static const int next[3] = {1, 2, 0};
            int i = 0;
            if (rot.m[1][1] > rot.m[0][0]) i = 1;
            if (rot.m[2][2] > rot.m[i][i]) i = 2;
            int j = next[i];
            int k = next[j];
            Real root = std::sqrt(rot.m[i][i] - rot.m[j][j] - rot.m[k][k] + 1.0f);
            Real* quat[3] = {&x, &y, &z};
            *quat[i] = 0.5f * root;
            root = 0.5f / root;
            w = (rot.m[k][j] - rot.m[j][k]) * root;
            *quat[j] = (rot.m[j][i] + rot.m[i][j]) * root;
            *quat[k] = (rot.m[k][i] + rot.m[i][k]) * root;
        }
    }

    Quaternion operator*(const Quaternion& rk) const
    {
        return {
            w * rk.w - x * rk.x - y * rk.y - z * rk.z,
            w * rk.x + x * rk.w + y * rk.z - z * rk.y,
            w * rk.y + y * rk.w + z * rk.x - x * rk.z,
            w * rk.z + z * rk.w + x * rk.y - y * rk.x
        };
    }

    Vector3 operator*(const Vector3& v) const
    {
        Vector3 qvec(x, y, z);
        Vector3 uv = qvec.crossProduct(v);
        Vector3 uuv = qvec.crossProduct(uv);
        uv *= (2.0f * w);
        uuv *= 2.0f;
        return v + uv + uuv;
    }

    Quaternion Inverse() const
    {
        Real norm = w * w + x * x + y * y + z * z;
        if (norm > 0.0f)
        {
            Real invNorm = 1.0f / norm;
            return {w * invNorm, -x * invNorm, -y * invNorm, -z * invNorm};
        }
        return ZERO;
    }

    Real normalise()
    {
        Real len = std::sqrt(w * w + x * x + y * y + z * z);
        if (len > 1e-12f)
        {
            Real inv = 1.0f / len;
            w *= inv; x *= inv; y *= inv; z *= inv;
        }
        return len;
    }

    static const Quaternion IDENTITY;
    static const Quaternion ZERO;
};

inline const Quaternion Quaternion::IDENTITY{1.f, 0.f, 0.f, 0.f};
inline const Quaternion Quaternion::ZERO{0.f, 0.f, 0.f, 0.f};

inline Quaternion Vector3::getRotationTo(const Vector3& dest, const Vector3& fallbackAxis) const
{
    Vector3 v0 = this->normalisedCopy();
    Vector3 v1 = dest.normalisedCopy();
    Real d = v0.dotProduct(v1);
    if (d >= 1.0f)
    {
        return Quaternion::IDENTITY;
    }
    if (d < (1e-6f - 1.0f))
    {
        if (fallbackAxis != Vector3::ZERO)
        {
            return Quaternion(Radian(Math::PI), fallbackAxis);
        }
        Vector3 axis = Vector3::UNIT_X.crossProduct(*this);
        if (axis.isZeroLength()) axis = Vector3::UNIT_Y.crossProduct(*this);
        axis.normalise();
        return Quaternion(Radian(Math::PI), axis);
    }
    Real s = std::sqrt((1.0f + d) * 2.0f);
    Real invs = 1.0f / s;
    Vector3 c = v0.crossProduct(v1);
    Quaternion q(s * 0.5f, c.x * invs, c.y * invs, c.z * invs);
    q.normalise();
    return q;
}

class Plane
{
public:
    Vector3 normal = Vector3::UNIT_Y;
    Real d = 0.f;

    Plane() = default;
    Plane(const Vector3& rkNormal, Real fConstant) : normal(rkNormal), d(-fConstant) {}
    Plane(const Vector3& rkNormal, const Vector3& rkPoint)
        : normal(rkNormal), d(-rkNormal.dotProduct(rkPoint)) {}

    Vector3 projectVector(const Vector3& v) const
    {
        // Match Ogre::Plane::projectVector (orthogonal projection onto plane normal direction)
        return v - normal * (normal.dotProduct(v));
    }
};

class AxisAlignedBox
{
public:
    enum Extent { EXTENT_NULL, EXTENT_FINITE, EXTENT_INFINITE };

    Vector3 mMinimum{0.f, 0.f, 0.f};
    Vector3 mMaximum{0.f, 0.f, 0.f};
    Extent mExtent = EXTENT_NULL;

    AxisAlignedBox() = default;
    AxisAlignedBox(const Vector3& min, const Vector3& max)
        : mMinimum(min), mMaximum(max), mExtent(EXTENT_FINITE) {}

    static const AxisAlignedBox BOX_NULL;

    bool isNull() const { return mExtent == EXTENT_NULL; }
    void setNull() { mExtent = EXTENT_NULL; }
    const Vector3& getMinimum() const { return mMinimum; }
    const Vector3& getMaximum() const { return mMaximum; }
    void setMinimum(const Vector3& vec) { mMinimum = vec; mExtent = EXTENT_FINITE; }
    void setMaximum(const Vector3& vec) { mMaximum = vec; mExtent = EXTENT_FINITE; }

    void merge(const Vector3& point)
    {
        if (mExtent == EXTENT_NULL)
        {
            mMinimum = point;
            mMaximum = point;
            mExtent = EXTENT_FINITE;
        }
        else if (mExtent == EXTENT_FINITE)
        {
            mMinimum.makeFloor(point);
            mMaximum.makeCeil(point);
        }
    }

    void merge(const AxisAlignedBox& rhs)
    {
        if (rhs.mExtent == EXTENT_NULL) return;
        if (mExtent == EXTENT_NULL)
        {
            *this = rhs;
        }
        else
        {
            mMinimum.makeFloor(rhs.mMinimum);
            mMaximum.makeCeil(rhs.mMaximum);
        }
    }

    bool intersects(const AxisAlignedBox& b2) const
    {
        if (isNull() || b2.isNull()) return false;
        if (mMaximum.x < b2.mMinimum.x || mMaximum.y < b2.mMinimum.y || mMaximum.z < b2.mMinimum.z) return false;
        if (mMinimum.x > b2.mMaximum.x || mMinimum.y > b2.mMaximum.y || mMinimum.z > b2.mMaximum.z) return false;
        return true;
    }

    bool contains(const Vector3& v) const
    {
        if (isNull()) return false;
        return mMinimum.x <= v.x && v.x <= mMaximum.x &&
               mMinimum.y <= v.y && v.y <= mMaximum.y &&
               mMinimum.z <= v.z && v.z <= mMaximum.z;
    }
};

inline const AxisAlignedBox AxisAlignedBox::BOX_NULL{};

struct ColourValue
{
    Real r = 1.f, g = 1.f, b = 1.f, a = 1.f;
    ColourValue() = default;
    ColourValue(Real fr, Real fg, Real fb, Real fa = 1.f) : r(fr), g(fg), b(fb), a(fa) {}
};

class Ray
{
    Vector3 mOrigin{0.f, 0.f, 0.f};
    Vector3 mDirection{0.f, 0.f, 1.f};
public:
    Ray() = default;
    Ray(const Vector3& origin, const Vector3& direction) : mOrigin(origin), mDirection(direction) {}
    const Vector3& getOrigin() const { return mOrigin; }
    const Vector3& getDirection() const { return mDirection; }
    Vector3 getPoint(Real t) const { return mOrigin + mDirection * t; }
};

class SimpleSpline
{
    std::vector<Vector3> mPoints;
public:
    void addPoint(const Vector3& p) { mPoints.push_back(p); }
    void clear() { mPoints.clear(); }
    unsigned short getNumPoints() const { return static_cast<unsigned short>(mPoints.size()); }
    const Vector3& getPoint(unsigned short index) const { return mPoints[index]; }

    Vector3 interpolate(Real t) const
    {
        if (mPoints.empty()) return Vector3::ZERO;
        if (mPoints.size() == 1) return mPoints[0];
        t = Math::Clamp(t, 0.0f, 1.0f);
        Real fSeg = t * static_cast<Real>(mPoints.size() - 1);
        size_t segIdx = static_cast<size_t>(fSeg);
        if (segIdx >= mPoints.size() - 1) return mPoints.back();
        Real localT = fSeg - static_cast<Real>(segIdx);

        // Catmull-Rom / cubic spline matching Ogre::SimpleSpline
        const Vector3& p0 = (segIdx > 0) ? mPoints[segIdx - 1] : mPoints[segIdx];
        const Vector3& p1 = mPoints[segIdx];
        const Vector3& p2 = mPoints[segIdx + 1];
        const Vector3& p3 = (segIdx + 2 < mPoints.size()) ? mPoints[segIdx + 2] : mPoints[segIdx + 1];

        Real t2 = localT * localT;
        Real t3 = t2 * localT;
        return 0.5f * ((2.0f * p1) +
                       (-p0 + p2) * localT +
                       (2.0f * p0 - 5.0f * p1 + 4.0f * p2 - p3) * t2 +
                       (-p0 + 3.0f * p1 - 3.0f * p2 + p3) * t3);
    }
};

struct StringUtil
{
    static void trim(String& str, bool left = true, bool right = true)
    {
        static const String delims = " \t\r\n";
        if (right) str.erase(str.find_last_not_of(delims) + 1);
        if (left) str.erase(0, str.find_first_not_of(delims));
    }

    static void toLowerCase(String& str)
    {
        std::transform(str.begin(), str.end(), str.begin(), [](unsigned char c) { return static_cast<char>(std::tolower(c)); });
    }

    static StringVector split(const String& str, const String& delims = "\t\n ", unsigned int maxSplits = 0)
    {
        StringVector ret;
        size_t numSplits = 0;
        size_t start = 0, pos = 0;
        do
        {
            pos = str.find_first_of(delims, start);
            if (pos == start)
            {
                start = pos + 1;
            }
            else if (pos == String::npos || (maxSplits && numSplits == maxSplits))
            {
                ret.push_back(str.substr(start));
                break;
            }
            else
            {
                ret.push_back(str.substr(start, pos - start));
                start = pos + 1;
            }
            start = str.find_first_not_of(delims, start);
            ++numSplits;
        } while (pos != String::npos);
        return ret;
    }
};

struct StringConverter
{
    static Real parseReal(const String& val, Real defaultValue = 0.0f)
    {
        if (val.empty()) return defaultValue;
        char* end = nullptr;
        float r = std::strtof(val.c_str(), &end);
        return (end == val.c_str()) ? defaultValue : r;
    }

    static int parseInt(const String& val, int defaultValue = 0)
    {
        if (val.empty()) return defaultValue;
        char* end = nullptr;
        long r = std::strtol(val.c_str(), &end, 10);
        return (end == val.c_str()) ? defaultValue : static_cast<int>(r);
    }

    static ColourValue parseColourValue(const String& val, const ColourValue& def = ColourValue())
    {
        auto vec = StringUtil::split(val, " ,\t");
        if (vec.size() < 3) return def;
        return ColourValue(
            parseReal(vec[0], def.r),
            parseReal(vec[1], def.g),
            parseReal(vec[2], def.b),
            vec.size() >= 4 ? parseReal(vec[3], def.a) : 1.0f);
    }

    static String toString(int v) { return std::to_string(v); }
    static String toString(Real v)
    {
        std::ostringstream oss;
        oss << v;
        return oss.str();
    }
};

} // namespace Ogre
