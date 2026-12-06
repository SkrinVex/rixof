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
        "assets/assets/terrains/nlabs_cm05/terrain.json" \
        "assets/assets/terrains/nlabs_cm05/meshes/CMFloor.rormesh" \
        "assets/assets/terrains/nlabs_cm05/meshes/CMFloorCOL.rormesh" \
        "assets/assets/terrains/nlabs_cm05/preview.png.import" \
        "assets/assets/terrains/proving_ground/terrain.json" \
        "assets/assets/terrains/proving_ground/preview.png.import" \
        "assets/assets/terrains/rock_crawl_heaven/terrain.json" \
        "assets/assets/terrains/rock_crawl_heaven/heightmap.r16" \
        "assets/assets/terrains/rock_crawl_heaven/groundmap.raw" \
        "assets/assets/terrains/rock_crawl_heaven/preview.png.import" \
        "assets/assets/terrains/rock_crawl_heaven/textures/terrain_splat_mask.png.import" \
        "assets/assets/terrains/auriga/terrain.json" \
        "assets/assets/terrains/auriga/heightmap.r16" \
        "assets/assets/terrains/auriga/groundmap.raw" \
        "assets/assets/terrains/auriga/meshes/AurigaCrashTest01.rormesh" \
        "assets/assets/terrains/auriga/textures/terrain_splat_mask.png.import" \
        "assets/assets/vehicles/accord/vehicle.json" \
        "assets/assets/vehicles/accord/accord.truck" \
        "assets/assets/vehicles/accord/accordb.truck" \
        "assets/assets/vehicles/accord/accordc.truck" \
        "assets/assets/vehicles/accord/accordd.truck" \
        "assets/assets/vehicles/accord/meshes/accord.rormesh" \
        "assets/assets/vehicles/accord/meshes/accordwheel.rormesh" \
        "assets/assets/vehicles/accord/meshes/accordwindshield.rormesh" \
        "assets/assets/vehicles/accord/textures/accord.png.import" \
        "assets/assets/vehicles/accord/textures/accord_dmg.png.import" \
        "assets/assets/vehicles/accord/textures/accordglass.png.import" \
        "assets/assets/vehicles/accord/textures/accordglass_dmg.png.import" \
        "assets/assets/vehicles/accord/sounds/accordmed_acc.wav.import" \
        "assets/assets/vehicles/gavril_mv4/vehicle.json" \
        "assets/assets/vehicles/gavril_mv4/gavrilmv4.truck" \
        "assets/assets/vehicles/gavril_mv4/gavrilmv4r.truck" \
        "assets/assets/vehicles/gavril_mv4/gavrilmv4s.truck" \
        "assets/assets/vehicles/gavril_mv4/meshes/mv4.rormesh" \
        "assets/assets/vehicles/gavril_mv4/meshes/mv4interior.rormesh" \
        "assets/assets/vehicles/gavril_mv4/meshes/mv4tireF.rormesh" \
        "assets/assets/vehicles/gavril_mv4/textures/mv4.png.import" \
        "assets/assets/vehicles/gavril_mv4/textures/mv4interior.png.import" \
        "assets/assets/vehicles/gavril_mv4/textures/mv4wheelband.png.import" \
        "assets/assets/vehicles/gavril_mv4/sounds/mv4med_acc.wav.import" \
        "assets/assets/vehicles/gavril_mv4/sounds/mv4rmed.wav.import" \
        "assets/assets/vehicles/scania_r560/vehicle.json" \
        "assets/assets/vehicles/scania_r560/a234UID-ScaniaR560sidepipe.truck" \
        "assets/assets/vehicles/scania_r560/a234UID-ScaniaR560rigid.truck" \
        "assets/assets/vehicles/scania_r560/meshes/a234UIDscaniacab.rormesh" \
        "assets/assets/vehicles/scania_r560/meshes/a234UIDscania6x2frame1.rormesh" \
        "assets/assets/vehicles/scania_r560/meshes/a234UIDscania6x2framerigid.rormesh" \
        "assets/assets/vehicles/scania_r560/meshes/dashboarda234UIDscani.rormesh" \
        "assets/assets/vehicles/scania_r560/textures/a234UIDscaniaTLcabtex.png.import" \
        "assets/assets/vehicles/scania_r560/textures/a234UIDscaniawindows.png.import" \
        "assets/assets/vehicles/scania_r560/sounds/a234UID-ScaniaRidle.wav.import" \
        "assets/assets/vehicles/scania_r560/sounds/a234UID-ScaniaRforce.wav.import" \
        "assets/assets/vehicles/ekeri/vehicle.json" \
        "assets/assets/vehicles/ekeri/korppi-201012111600-ekeri.trailer" \
        "assets/assets/vehicles/ekeri/korppi-201012111600-ekerigid.trailer" \
        "assets/assets/vehicles/ekeri/meshes/korppi-201012111600-ekeri.rormesh" \
        "assets/assets/vehicles/ekeri/meshes/korppi-201012111600-ekeridolly.rormesh" \
        "assets/assets/vehicles/ekeri/textures/korppi-201012111600-ekeri.png.import" \
        "assets/assets/vehicles/cone_pack/vehicle.json" \
        "assets/assets/vehicles/cone_pack/LargeCone.load" \
        "assets/assets/vehicles/construction_signage/vehicle.json" \
        "assets/assets/vehicles/industrial_loads/vehicle.json" \
        "assets/assets/vehicles/skid_pack/vehicle.json" \
        "assets/assets/vehicles/rock_pack/vehicle.json" \
        "assets/assets/sounds/default_turn_signal.wav.import" \
        "assets/assets/ui/splash_rixof.png.import" \
        "assets/.godot/imported/accord.png-" \
        "assets/.godot/imported/accord_dmg.png-" \
        "assets/.godot/imported/accordglass.png-" \
        "assets/.godot/imported/mv4.png-" \
        "assets/.godot/imported/mv4interior.png-" \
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
