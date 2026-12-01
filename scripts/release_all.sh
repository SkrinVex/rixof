#!/usr/bin/env bash
# One-command Rixof Release Pipeline:
#   1. Builds Linux x86_64 host + tests, Android arm64-v8a Release .so, and Windows x86_64 Release DLL
#   2. Runs C++ Level A/B tests (including Full-Fleet 2000 Hz Stability Audit) + Godot 4.7.2 Runtime Suite
#   3. Exports AES-256 encrypted Signed Android Release APK + Windows x86_64 Release ZIP
#   4. Verifies Release APK signature, ELF AArch64 headers, entry symbol, zero GDScript leaks, and SHA-256 parity
#   5. Optionally delivers verified builds to Telegram (--send-tg [--caption "..."])
#
# Usage:
#   ./scripts/release_all.sh [all|android|windows] [--skip-tests] [--send-tg] [--caption "Release notes"]
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SDK_ROOT="${ANDROID_SDK_ROOT:-/home/komari/Android/Sdk}"
NDK_TOOLCHAIN="${SDK_ROOT}/ndk/26.1.10909125/build/cmake/android.toolchain.cmake"
GODOT_BIN="${GODOT_BIN:-/usr/local/bin/godot4}"
export PATH="${SDK_ROOT}/cmake/3.22.1/bin:${PATH}"

TARGET="all"
SKIP_TESTS=0
SEND_TG=0
TG_CAPTION=""

while [ $# -gt 0 ]; do
    case "$1" in
        all|android|windows)
            TARGET="$1"
            shift
            ;;
        --skip-tests)
            SKIP_TESTS=1
            shift
            ;;
        --send-tg)
            SEND_TG=1
            shift
            ;;
        --caption)
            TG_CAPTION="${2:?--caption requires a value}"
            shift 2
            ;;
        -h|--help)
            sed -n '2,12p' "$0"
            exit 0
            ;;
        *)
            echo "Unknown argument: $1" >&2
            exit 2
            ;;
    esac
done

JOBS="$(nproc)"

echo "=== [1/5] Building Native C++17 Libraries (target=${TARGET}) ==="
if [ "${SKIP_TESTS}" -eq 0 ]; then
    if [ ! -f "${ROOT}/build/linux-x86_64/build.ninja" ]; then
        cmake -S "${ROOT}/source/android_port" -B "${ROOT}/build/linux-x86_64" -GNinja \
            -DCMAKE_BUILD_TYPE=Debug -DROR_BUILD_GDEXTENSION=ON -DROR_BUILD_TESTS=ON
    fi
    cmake --build "${ROOT}/build/linux-x86_64" -j"${JOBS}"
    cp -f "${ROOT}/godot_project/bin/libRoRGDExtension.linux.template_debug.x86_64.so" \
          "${ROOT}/godot_project/bin/libRoRGDExtension.linux.template_release.x86_64.so"
fi

if [ "${TARGET}" = "all" ] || [ "${TARGET}" = "android" ]; then
    if [ ! -f "${ROOT}/build/android-arm64-release/build.ninja" ]; then
        cmake -S "${ROOT}/source/android_port" -B "${ROOT}/build/android-arm64-release" -GNinja \
            -DCMAKE_TOOLCHAIN_FILE="${NDK_TOOLCHAIN}" \
            -DANDROID_ABI=arm64-v8a \
            -DANDROID_PLATFORM=android-24 \
            -DCMAKE_BUILD_TYPE=Release \
            -DROR_BUILD_GDEXTENSION=ON \
            -DROR_BUILD_TESTS=OFF
    fi
    cmake --build "${ROOT}/build/android-arm64-release" -j"${JOBS}"
fi

if [ "${TARGET}" = "all" ] || [ "${TARGET}" = "windows" ]; then
    if [ ! -f "${ROOT}/build/windows-x86_64-release/build.ninja" ]; then
        cmake -S "${ROOT}/source/android_port" -B "${ROOT}/build/windows-x86_64-release" -GNinja \
            -DCMAKE_SYSTEM_NAME=Windows \
            -DCMAKE_C_COMPILER=x86_64-w64-mingw32-gcc \
            -DCMAKE_CXX_COMPILER=x86_64-w64-mingw32-g++ \
            -DCMAKE_BUILD_TYPE=Release \
            -DROR_BUILD_GDEXTENSION=ON \
            -DROR_BUILD_TESTS=OFF
    fi
    cmake --build "${ROOT}/build/windows-x86_64-release" -j"${JOBS}"
fi

if [ "${SKIP_TESTS}" -eq 0 ]; then
    echo "=== [2/5] Running C++ Level A/B Tests & Godot Runtime Suite ==="
    ctest --test-dir "${ROOT}/build/linux-x86_64" --output-on-failure
    "${GODOT_BIN}" --headless --path "${ROOT}/godot_project" --script res://tests/test_godot_runtime.gd
else
    echo "=== [2/5] Skipping tests (--skip-tests) ==="
fi

echo "=== [3/5] Exporting AES-256 Encrypted Signed Release Builds (${TARGET}) ==="
bash "${ROOT}/scripts/export_encrypted_release.sh" "${TARGET}"

echo "=== [4/5] Verifying Release Artifacts (ELF / Signature / SHA-256 Parity) ==="
if [ "${TARGET}" = "all" ] || [ "${TARGET}" = "android" ]; then
    bash "${ROOT}/scripts/verify_android_apk.sh" "${ROOT}/build/rixof-release.apk"
fi
if [ "${TARGET}" = "all" ] || [ "${TARGET}" = "windows" ]; then
    python3 - "${ROOT}/build/Rixof-Windows-x86_64.zip" "${ROOT}/godot_project/bin/rixof_physics.dll" <<'PY'
import hashlib, sys, zipfile
zip_path, dll_path = sys.argv[1:3]
expected = hashlib.sha256(open(dll_path, "rb").read()).hexdigest()
with zipfile.ZipFile(zip_path) as zf:
    actual = hashlib.sha256(zf.read("Rixof-Windows-x86_64/rixof_physics.dll")).hexdigest()
print(f"  [OK] Windows DLL SHA-256 matches built binary ({actual[:16]}...)")
assert actual == expected, f"Stale rixof_physics.dll in Windows ZIP! zip={actual} != built={expected}"
PY
fi

if [ "${SEND_TG}" -eq 1 ]; then
    echo "=== [5/5] Delivering Verified Release Builds to Telegram ==="
    TG_ARGS=("${TARGET}")
    if [ -n "${TG_CAPTION}" ]; then
        TG_ARGS+=(--caption "${TG_CAPTION}")
    fi
    python3 "${ROOT}/scripts/send_builds_tg.py" "${TG_ARGS[@]}"
else
    echo "=== [5/5] Telegram delivery skipped (pass --send-tg to upload) ==="
fi

echo "=== RIXOF RELEASE PIPELINE COMPLETE ==="
