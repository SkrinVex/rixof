#!/usr/bin/env bash
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SDK_ROOT="${ANDROID_SDK_ROOT:-${HOME}/Android/Sdk}"
APK_PATH="${1:-${REPO_ROOT}/build/rixof-debug.apk}"
APKSIGNER="$(find "${SDK_ROOT}/build-tools" -name apksigner -type f 2>/dev/null | sort -V | tail -n 1)"
AAPT2="$(find "${SDK_ROOT}/build-tools" -name aapt2 -type f 2>/dev/null | sort -V | tail -n 1)"
NDK_BIN_DIR="${SDK_ROOT}/ndk/26.1.10909125/toolchains/llvm/prebuilt/linux-x86_64/bin"
READELF="${NDK_BIN_DIR}/llvm-readelf"
NM_TOOL="${NDK_BIN_DIR}/llvm-nm"

[ -s "${APK_PATH}" ] || { echo "[FAIL] Missing or empty APK: ${APK_PATH}" >&2; exit 1; }
[ -x "${APKSIGNER}" ] || { echo "[FAIL] Missing apksigner under ${SDK_ROOT}/build-tools" >&2; exit 1; }
[ -x "${AAPT2}" ] || { echo "[FAIL] Missing aapt2 under ${SDK_ROOT}/build-tools" >&2; exit 1; }
echo "=== Verifying Android APK: ${APK_PATH} ($(du -h "${APK_PATH}" | cut -f1)) ==="

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "${TMP_DIR}"' EXIT

echo "[1/5] Verifying APK v1/v2/v3 cryptographic signature..."
"${APKSIGNER}" verify --verbose --print-certs "${APK_PATH}"

echo "[2/5] Inspecting AndroidManifest via aapt2 dump badging & xmltree..."
"${AAPT2}" dump badging "${APK_PATH}" > "${TMP_DIR}/badging.txt"
"${AAPT2}" dump xmltree "${APK_PATH}" --file AndroidManifest.xml > "${TMP_DIR}/manifest.txt"
head -n 15 "${TMP_DIR}/badging.txt"
grep -q "name='com.SkrinVex.Rixof'" "${TMP_DIR}/badging.txt" || { echo "[FAIL] Wrong package name" >&2; exit 1; }
grep -q "native-code: 'arm64-v8a'" "${TMP_DIR}/badging.txt" || { echo "[FAIL] Missing arm64-v8a native-code" >&2; exit 1; }
grep -q "uses-gl-es: '0x30000'" "${TMP_DIR}/badging.txt" || { echo "[FAIL] Missing GLES 3.0 requirement" >&2; exit 1; }
grep -q "com.godot.game.GodotApp" "${TMP_DIR}/manifest.txt" || { echo "[FAIL] Missing GodotApp activity" >&2; exit 1; }
grep -q "android.intent.category.LAUNCHER" "${TMP_DIR}/manifest.txt" || { echo "[FAIL] Missing LAUNCHER intent-filter" >&2; exit 1; }
python3 - "${TMP_DIR}/manifest.txt" <<'PY'
import re, sys
txt = open(sys.argv[1], encoding="utf-8").read()
auths = re.findall(r'android:authorities\([^)]*\)=["\']([^"\']+)["\']', txt)
print(f"  [OK] Provider authorities: {auths}")
assert len(auths) == len(set(auths)), f"DUPLICATE provider authorities in AndroidManifest.xml: {auths}"
assert "com.SkrinVex.Rixof.fileprovider" in auths, f"Missing FileProvider authority: {auths}"
assert "com.SkrinVex.Rixof.androidx-startup" in auths, f"Missing androidx-startup authority: {auths}"
PY

echo "[3/5] Checking native arm64-v8a libraries & packaged Godot assets in APK..."
unzip -l "${APK_PATH}" > "${TMP_DIR}/apk_list.txt"
grep -qF "lib/arm64-v8a/libgodot_android.so" "${TMP_DIR}/apk_list.txt" || { echo "[FAIL] Missing lib/arm64-v8a/libgodot_android.so inside APK" >&2; exit 1; }
echo "  [OK] lib/arm64-v8a/libgodot_android.so"

GDEXT_SO_REL=""
BUILD_KIND=""
if grep -qF "lib/arm64-v8a/libRoRGDExtension.android.template_release.arm64.so" "${TMP_DIR}/apk_list.txt"; then
    GDEXT_SO_REL="lib/arm64-v8a/libRoRGDExtension.android.template_release.arm64.so"
    BUILD_KIND="release"
elif grep -qF "lib/arm64-v8a/libRoRGDExtension.android.template_debug.arm64.so" "${TMP_DIR}/apk_list.txt"; then
    GDEXT_SO_REL="lib/arm64-v8a/libRoRGDExtension.android.template_debug.arm64.so"
    BUILD_KIND="debug"
else
    echo "[FAIL] Missing RoRGDExtension arm64-v8a .so (neither debug nor release found)" >&2
    exit 1
fi
echo "  [OK] Detected ${BUILD_KIND^^} APK (${GDEXT_SO_REL})"

if [ "${BUILD_KIND}" = "release" ] && grep -qF "assets/assets.sparsepck" "${TMP_DIR}/apk_list.txt"; then
    echo "  [OK] Encrypted sparse PCK layout detected (assets/assets.sparsepck)"
    python3 - "${APK_PATH}" "${GDEXT_SO_REL}" "${REPO_ROOT}/godot_project/bin/libRoRGDExtension.android.template_release.arm64.so" <<'PY'
import hashlib, sys, zipfile
apk_path, so_rel, built_so = sys.argv[1:4]
with zipfile.ZipFile(apk_path) as zf:
    names = zf.namelist()
    hashed_assets = [n for n in names if n.startswith("assets/") and len(n) == len("assets/") + 64]
    plain_gd = [n for n in names if n.endswith(".gd")]
    leaked = []
    for n in names:
        if n.endswith(".gd") or n.endswith(".gdc"):
            data = zf.read(n)
            if b"func _ready" in data or b"modhub_api_url" in data:
                leaked.append(n)
    print(f"  [OK] Encrypted asset entries={len(hashed_assets)}, plain_gd={len(plain_gd)}, leaks={len(leaked)}")
    assert len(hashed_assets) >= 500, f"Too few encrypted asset entries ({len(hashed_assets)})"
    assert not plain_gd, f"Unexpected plaintext .gd files in Release APK: {plain_gd}"
    assert not leaked, f"Plaintext GDScript leaked in Release APK: {leaked}"
    apk_sha = hashlib.sha256(zf.read(so_rel)).hexdigest()
    built_sha = hashlib.sha256(open(built_so, "rb").read()).hexdigest()
    print(f"  [OK] Release .so SHA-256 matches built binary ({apk_sha[:16]}...)")
    assert apk_sha == built_sha, f"Stale .so inside Release APK! apk={apk_sha} != built={built_sha}"
PY
else
    for required in \
        "assets/assets/catalog_index.json" \
        "assets/assets/terrains/rixof_proving_grounds/terrain.json" \
        "assets/assets/terrains/rixof_proving_grounds/heightmap.png.import" \
        "assets/assets/terrains/rixof_proving_grounds/ground_map.bin" \
        "assets/assets/terrains/rixof_proving_grounds/preview.png.import" \
        "assets/assets/terrains/rixof_proving_grounds/meshes/fuel_station.rormesh" \
        "assets/assets/vehicles/kurogane_s86/vehicle.json" \
        "assets/assets/vehicles/kurogane_s86/kurogane_s86_gt.truck" \
        "assets/assets/vehicles/kurogane_s86/kurogane_s86_drift.truck" \
        "assets/assets/vehicles/kurogane_s86/kurogane_s86_rally.truck" \
        "assets/assets/vehicles/kurogane_s86/preview.png.import" \
        "assets/assets/ror_shared/materials_index.json" \
        "assets/assets/sounds/default_turn_signal.wav.import" \
        "assets/assets/ui/splash_rixof.png.import" \
        "assets/assets/config/ground_models.cfg" \
        "assets/assets/config/torque_models.cfg" \
        "assets/assets/config/inertia_models.cfg" \
        "assets/ror_gdextension.gdextension"; do
        grep -qF "${required}" "${TMP_DIR}/apk_list.txt" || { echo "[FAIL] Missing ${required} inside APK" >&2; exit 1; }
        echo "  [OK] ${required}"
    done
fi

echo "[4/5] Verifying extracted arm64-v8a GDExtension ELF headers..."
unzip -q -o "${APK_PATH}" "${GDEXT_SO_REL}" -d "${TMP_DIR}"
EXTRACTED_SO="${TMP_DIR}/${GDEXT_SO_REL}"

"${READELF}" -h "${EXTRACTED_SO}" > "${TMP_DIR}/elf_hdr.txt"
grep -q "AArch64" "${TMP_DIR}/elf_hdr.txt" || { echo "[FAIL] Extracted .so is not AArch64" >&2; exit 1; }
echo "  [OK] ELF Machine: AArch64"

echo "[5/5] Checking NEEDED shared libs and GDExtension entry symbol..."
"${READELF}" -d "${EXTRACTED_SO}" | grep "NEEDED"
"${NM_TOOL}" -D "${EXTRACTED_SO}" > "${TMP_DIR}/nm_dyn.txt"
grep "ror_gdextension_library_init" "${TMP_DIR}/nm_dyn.txt" || { echo "[FAIL] Missing ror_gdextension_library_init export" >&2; exit 1; }

echo "=== ALL LEVEL C APK VERIFICATIONS PASSED (${BUILD_KIND^^}) ==="
