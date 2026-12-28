#pragma once

#include <cstdint>
#include <string>
#include <vector>

namespace RoR {

/// Decodes popular compressed/lossless audio formats (.m4a, .aac, .flac, .opus, .mp4, .wma, etc.)
/// into a standard 16-bit PCM RIFF WAV buffer using platform-native codecs:
///   - Android: NDK MediaExtractor + MediaCodec (libmediandk)
///   - Windows: Media Foundation IMFSourceReader
///   - Linux:   ffmpeg subprocess pipe (no shell)
/// Thread-safe: safe to invoke from Godot's WorkerThreadPool.
std::vector<uint8_t> DecodeAudioToWav(
    const uint8_t* data,
    size_t size,
    const std::string& extHint,
    const std::string& tempDir = "");

} // namespace RoR
