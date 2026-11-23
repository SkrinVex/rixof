#!/usr/bin/env bash
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SDK_ROOT="${ANDROID_SDK_ROOT:-/home/agy2/.gemini/antigravity-cli/scratch/android-sdk}"
NDK_TOOLCHAIN="${SDK_ROOT}/ndk/26.1.10909125/build/cmake/android.toolchain.cmake"
GODOT_BIN="${GODOT_BIN:-/usr/local/bin/godot4}"

export PATH="${SDK_ROOT}/cmake/3.22.1/bin:${PATH}"

echo "=== [1/4] Building & testing Linux x86_64 host core, tests, and GDExtension ==="
cmake -S "${REPO_ROOT}/source/android_port" -B "${REPO_ROOT}/build/linux-x86_64" -GNinja \
    -DCMAKE_BUILD_TYPE=Debug \
    -DROR_BUILD_GDEXTENSION=ON \
    -DROR_BUILD_TESTS=ON
cmake --build "${REPO_ROOT}/build/linux-x86_64" -j"$(nproc)"
cp -f "${REPO_ROOT}/godot_project/bin/libRoRGDExtension.linux.template_debug.x86_64.so" \
      "${REPO_ROOT}/godot_project/bin/libRoRGDExtension.linux.template_release.x86_64.so"
ctest --test-dir "${REPO_ROOT}/build/linux-x86_64" --output-on-failure

echo "=== [2/4] Running Godot 4.7.2 headless runtime & GDExtension integration suite ==="
"${GODOT_BIN}" --headless --path "${REPO_ROOT}/godot_project" --script res://tests/test_godot_runtime.gd

echo "=== [3/4] Cross-compiling RoRGDExtension for Android arm64-v8a (Debug & Release) ==="
cmake -S "${REPO_ROOT}/source/android_port" -B "${REPO_ROOT}/build/android-arm64-debug" -GNinja \
    -DCMAKE_TOOLCHAIN_FILE="${NDK_TOOLCHAIN}" \
    -DANDROID_ABI=arm64-v8a \
    -DANDROID_PLATFORM=android-24 \
    -DCMAKE_BUILD_TYPE=Debug \
    -DROR_BUILD_GDEXTENSION=ON \
    -DROR_BUILD_TESTS=ON
cmake --build "${REPO_ROOT}/build/android-arm64-debug" -j"$(nproc)"

cmake -S "${REPO_ROOT}/source/android_port" -B "${REPO_ROOT}/build/android-arm64-release" -GNinja \
    -DCMAKE_TOOLCHAIN_FILE="${NDK_TOOLCHAIN}" \
    -DANDROID_ABI=arm64-v8a \
    -DANDROID_PLATFORM=android-24 \
    -DCMAKE_BUILD_TYPE=Release \
    -DROR_BUILD_GDEXTENSION=ON \
    -DROR_BUILD_TESTS=OFF
cmake --build "${REPO_ROOT}/build/android-arm64-release" -j"$(nproc)"

echo "=== [4/4] Exporting Android arm64-v8a APK via Godot 4.7.2 ==="
APK_OUT="${REPO_ROOT}/build/ror-android-debug.apk"
rm -f "${APK_OUT}"
"${GODOT_BIN}" --headless --path "${REPO_ROOT}/godot_project" --export-debug "Android" "${APK_OUT}"
ls -lh "${APK_OUT}"
