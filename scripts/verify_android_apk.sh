#!/usr/bin/env bash
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SDK_ROOT="${ANDROID_SDK_ROOT:-/home/agy2/.gemini/antigravity-cli/scratch/android-sdk}"
APK_PATH="${1:-${REPO_ROOT}/build/ror-android-debug.apk}"
APKSIGNER="${SDK_ROOT}/build-tools/34.0.0/apksigner"
AAPT2="${SDK_ROOT}/build-tools/34.0.0/aapt2"
NDK_BIN_DIR="${SDK_ROOT}/ndk/26.1.10909125/toolchains/llvm/prebuilt/linux-x86_64/bin"
READELF="${NDK_BIN_DIR}/llvm-readelf"
NM_TOOL="${NDK_BIN_DIR}/llvm-nm"

[ -s "${APK_PATH}" ] || { echo "[FAIL] Missing or empty APK: ${APK_PATH}" >&2; exit 1; }
echo "=== Verifying Android APK: ${APK_PATH} ($(du -h "${APK_PATH}" | cut -f1)) ==="

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "${TMP_DIR}"' EXIT

echo "[1/5] Verifying APK v1/v2/v3 cryptographic signature..."
"${APKSIGNER}" verify --verbose --print-certs "${APK_PATH}"

echo "[2/5] Inspecting AndroidManifest via aapt2 dump badging & xmltree..."
"${AAPT2}" dump badging "${APK_PATH}" > "${TMP_DIR}/badging.txt"
"${AAPT2}" dump xmltree "${APK_PATH}" --file AndroidManifest.xml > "${TMP_DIR}/manifest.txt"
head -n 15 "${TMP_DIR}/badging.txt"
grep -q "name='org.rigsofrods.android'" "${TMP_DIR}/badging.txt" || { echo "[FAIL] Wrong package name" >&2; exit 1; }
grep -q "native-code: 'arm64-v8a'" "${TMP_DIR}/badging.txt" || { echo "[FAIL] Missing arm64-v8a native-code" >&2; exit 1; }
grep -q "uses-gl-es: '0x30000'" "${TMP_DIR}/badging.txt" || { echo "[FAIL] Missing GLES 3.0 requirement" >&2; exit 1; }
grep -q "com.godot.game.GodotApp" "${TMP_DIR}/manifest.txt" || { echo "[FAIL] Missing GodotApp activity" >&2; exit 1; }
grep -q "android.intent.category.LAUNCHER" "${TMP_DIR}/manifest.txt" || { echo "[FAIL] Missing LAUNCHER intent-filter" >&2; exit 1; }

echo "[3/5] Checking native arm64-v8a libraries & packaged Godot assets in APK..."
unzip -l "${APK_PATH}" > "${TMP_DIR}/apk_list.txt"
for required in \
    "lib/arm64-v8a/libgodot_android.so" \
    "lib/arm64-v8a/libRoRGDExtension.android.template_debug.arm64.so" \
    "assets/assets/vehicles/accord/accord.truck" \
    "assets/assets/vehicles/accord/meshes/accord.rormesh" \
    "assets/assets/vehicles/accord/meshes/accordwheel.rormesh" \
    "assets/assets/vehicles/accord/meshes/accordwindshield.rormesh" \
    "assets/assets/vehicles/accord/textures/accord.png.import" \
    "assets/assets/vehicles/accord/textures/accord_dmg.png.import" \
    "assets/assets/vehicles/accord/textures/accordglass.png.import" \
    "assets/assets/vehicles/accord/textures/accordglass_dmg.png.import" \
    "assets/.godot/imported/accord.png-" \
    "assets/.godot/imported/accord_dmg.png-" \
    "assets/.godot/imported/accordglass.png-" \
    "assets/assets/vehicles/ror_offroad.truck" \
    "assets/assets/vehicles/b6b0UID-semi.truck" \
    "assets/assets/vehicles/95bbUID-agoras.truck" \
    "assets/assets/config/simple2_groundmodel.cfg" \
    "assets/assets/config/torque_models.cfg" \
    "assets/assets/config/inertia_models.cfg" \
    "assets/ror_gdextension.gdextension"; do
    grep -qF "${required}" "${TMP_DIR}/apk_list.txt" || { echo "[FAIL] Missing ${required} inside APK" >&2; exit 1; }
    echo "  [OK] ${required}"
done

echo "[4/5] Verifying extracted arm64-v8a GDExtension ELF headers..."
unzip -q -o "${APK_PATH}" "lib/arm64-v8a/libRoRGDExtension.android.template_debug.arm64.so" -d "${TMP_DIR}"
EXTRACTED_SO="${TMP_DIR}/lib/arm64-v8a/libRoRGDExtension.android.template_debug.arm64.so"

"${READELF}" -h "${EXTRACTED_SO}" > "${TMP_DIR}/elf_hdr.txt"
grep -q "AArch64" "${TMP_DIR}/elf_hdr.txt" || { echo "[FAIL] Extracted .so is not AArch64" >&2; exit 1; }
echo "  [OK] ELF Machine: AArch64"

echo "[5/5] Checking NEEDED shared libs and GDExtension entry symbol..."
"${READELF}" -d "${EXTRACTED_SO}" | grep "NEEDED"
"${NM_TOOL}" -D "${EXTRACTED_SO}" > "${TMP_DIR}/nm_dyn.txt"
grep "ror_gdextension_library_init" "${TMP_DIR}/nm_dyn.txt" || { echo "[FAIL] Missing ror_gdextension_library_init export" >&2; exit 1; }

echo "=== ALL LEVEL C APK VERIFICATIONS PASSED ==="
