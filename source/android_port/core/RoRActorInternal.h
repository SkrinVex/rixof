// Rixof: small helpers shared by the RoRActor*.cpp translation units.
#pragma once

#include "RoRActor.h"

#include <cctype>
#include <string>

namespace RoR {
namespace ActorDetail {
using namespace Ogre;

inline Matrix3 LiteQuatToMat(const Quaternion& q)
{
    const float xx = q.x * q.x, yy = q.y * q.y, zz = q.z * q.z;
    const float xy = q.x * q.y, xz = q.x * q.z, yz = q.y * q.z;
    const float wx = q.w * q.x, wy = q.w * q.y, wz = q.w * q.z;
    return Matrix3(
        1.f - 2.f * (yy + zz), 2.f * (xy - wz),       2.f * (xz + wy),
        2.f * (xy + wz),       1.f - 2.f * (xx + zz), 2.f * (yz - wx),
        2.f * (xz - wy),       2.f * (yz + wx),       1.f - 2.f * (xx + yy));
}

inline Vector3 LiteApplyInvInertiaWorld(const Matrix3& R, const Vector3& invI, const Vector3& vWorld)
{
    const Vector3 rx = R.GetColumn(0), ry = R.GetColumn(1), rz = R.GetColumn(2);
    const Vector3 vLoc(rx.dotProduct(vWorld), ry.dotProduct(vWorld), rz.dotProduct(vWorld));
    const Vector3 resLoc(vLoc.x * invI.x, vLoc.y * invI.y, vLoc.z * invI.z);
    return rx * resLoc.x + ry * resLoc.y + rz * resLoc.z;
}

inline std::string LiteToLower(std::string s)
{
    for (char& ch : s)
        ch = static_cast<char>(std::tolower(static_cast<unsigned char>(ch)));
    return s;
}

} // namespace ActorDetail
} // namespace RoR

using namespace RoR::ActorDetail;
