/*
    This source file is part of Rigs of Rods Android Port (Rixof)
    Native C++17 Ogre binary .mesh (v1.30 / v1.40 / v1.41) -> .rormesh converter
    for zero-dependency on-device Android mod importing.
*/

#pragma once

#include <cstdint>
#include <vector>

namespace RoR {

// Converts raw Ogre binary .mesh bytes into Rixof .rormesh (v1/v2/v3) bytes.
// Returns true on success and fills outRorMesh; returns false cleanly on invalid/corrupted data.
bool ConvertOgreMeshBytesToRorMesh(
    const uint8_t* data,
    size_t size,
    std::vector<uint8_t>& outRorMesh,
    bool preserveSubmeshes = true);

} // namespace RoR
