#!/usr/bin/env bash
# Exports AES-256 encrypted Release builds (Android arm64 signed APK + Windows x86_64 ZIP + Linux x86_64 ZIP)
# using custom compiled Godot 4.7.2 templates with baked-in SCRIPT_AES256_ENCRYPTION_KEY.
# Secrets are loaded strictly from ${HOME}/.rixof_secrets/ and NEVER persisted in export_presets.cfg or Git.
# Usage: scripts/export_encrypted_release.sh [all|android|windows|linux]
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PROJ="$ROOT/godot_project"
PRESETS="$PROJ/export_presets.cfg"
SECRETS_ENV="${RIXOF_SECRETS_ENV:-${HOME}/.rixof_secrets/release.env}"
TMPL_DIR="${RIXOF_ENCRYPTED_TEMPLATES:-${HOME}/.local/share/godot/export_templates/4.7.2.stable-encrypted}"
TARGET="${1:-all}" # all | android | windows | linux

if [ ! -f "$SECRETS_ENV" ]; then
  echo "Missing secrets file: $SECRETS_ENV" >&2
  exit 1
fi
# shellcheck disable=SC1090
source "$SECRETS_ENV"

if [ ! -f "$RIXOF_PCK_KEY_FILE" ]; then
  echo "Missing PCK encryption key file: $RIXOF_PCK_KEY_FILE" >&2
  exit 1
fi
PCK_KEY="$(tr -d '\r\n ' < "$RIXOF_PCK_KEY_FILE")"
if [ "${#PCK_KEY}" -ne 64 ]; then
  echo "Invalid PCK encryption key length (expected 64 hex chars, got ${#PCK_KEY})" >&2
  exit 1
fi

# Secrets (AES-256 script key, release keystore path/alias/password) are written ONLY to
# godot_project/.godot/export_credentials.cfg — the file Godot itself uses for PROPERTY_USAGE_SECRET export
# options. It lives in the git-ignored .godot/ directory, so even if this script is killed mid-export nothing
# secret can end up in the tracked export_presets.cfg. export_presets.cfg only receives non-secret switches
# (encrypt flags, custom template paths, export paths) and is restored on exit.
CREDS="$PROJ/.godot/export_credentials.cfg"
mkdir -p "$PROJ/.godot"
BACKUP_PRESETS="$(mktemp /tmp/export_presets_bak.XXXXXX)"
BACKUP_CREDS="$(mktemp /tmp/export_creds_bak.XXXXXX)"
cp -a "$PRESETS" "$BACKUP_PRESETS"
HAD_CREDS=0
if [ -f "$CREDS" ]; then cp -a "$CREDS" "$BACKUP_CREDS"; HAD_CREDS=1; fi
cleanup() {
  if [ -f "$BACKUP_PRESETS" ]; then
    cp -f "$BACKUP_PRESETS" "$PRESETS"
    rm -f "$BACKUP_PRESETS"
  fi
  if [ "$HAD_CREDS" -eq 1 ]; then
    cp -f "$BACKUP_CREDS" "$CREDS"
  else
    rm -f "$CREDS"
  fi
  rm -f "$BACKUP_CREDS"
}
trap cleanup EXIT

python3 - "$PRESETS" "$CREDS" "$TMPL_DIR" "$PCK_KEY" "$RIXOF_KEYSTORE_PATH" "$RIXOF_KEYSTORE_ALIAS" "$RIXOF_KEYSTORE_PASS" <<'PY'
import re, sys

presets_path, creds_path, tmpl_dir, pck_key, ks_path, ks_alias, ks_pass = sys.argv[1:8]

def q(v: str) -> str:
    return '"' + v.replace("\\", "\\\\").replace('"', '\\"') + '"'

# --- 1. Non-secret switches into export_presets.cfg (restored on exit) ---
txt = open(presets_path, "r", encoding="utf-8").read()
sections = re.split(r'(?m)^(\[[^\]]+\])\s*$', txt)
out = [sections[0]]

def set_kv(b, key, val):
    pat = re.compile(rf'(?m)^{re.escape(key)}=.*$')
    line = f'{key}={val}'
    if pat.search(b):
        return pat.sub(lambda _: line, b, count=1)
    return b.rstrip() + "\n" + line + "\n"

templates = {
    "[preset.0.options]": "android_release.apk",
    "[preset.1.options]": "linux_release.x86_64",
    "[preset.2.options]": "windows_release_x86_64.exe",
}
i = 1
while i < len(sections):
    hdr = sections[i]
    body = sections[i + 1] if i + 1 < len(sections) else ""
    i += 2
    if hdr in ("[preset.0]", "[preset.1]", "[preset.2]"):
        body = set_kv(body, "encrypt_pck", "true")
        body = set_kv(body, "encrypt_directory", "true")
        body = set_kv(body, "encryption_include_filters", '"*"')
        body = set_kv(body, "encryption_exclude_filters", '""')
        body = set_kv(body, "script_export_mode", "2")
        if hdr == "[preset.0]":
            body = set_kv(body, "export_path", '"../build/rixof-release.apk"')
    elif hdr in templates:
        body = set_kv(body, "custom_template/release", q(f"{tmpl_dir}/{templates[hdr]}"))
    out.append(hdr + "\n" + body)
merged = "".join(out)
for secret in (pck_key, ks_pass):
    assert secret and secret not in merged, "refusing to write a secret into export_presets.cfg"
open(presets_path, "w", encoding="utf-8").write(merged)

# --- 2. Secrets into the git-ignored .godot/export_credentials.cfg ---
creds = []
for n in (0, 1, 2):
    creds.append(f"[preset.{n}]\n\nscript_encryption_key={q(pck_key)}\n")
creds.append(
    "[preset.0.options]\n\n"
    f"keystore/release={q(ks_path)}\n"
    f"keystore/release_user={q(ks_alias)}\n"
    f"keystore/release_password={q(ks_pass)}\n"
)
import os
fd = os.open(creds_path, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
with os.fdopen(fd, "w", encoding="utf-8") as f:
    f.write("\n".join(creds))
PY

export GODOT_SCRIPT_ENCRYPTION_KEY="$PCK_KEY"

if [ "$TARGET" = "all" ] || [ "$TARGET" = "android" ]; then
  if [ ! -f "$TMPL_DIR/android_release.apk" ]; then
    echo "Missing encrypted Android template: $TMPL_DIR/android_release.apk" >&2
    exit 1
  fi
  echo "=== Exporting Encrypted Signed Android Release APK ==="
  rm -f "$ROOT/build/rixof-release.apk" "$ROOT/build/rixof-release.apk.idsig"
  /usr/local/bin/godot4 --headless --path "$PROJ" --export-release "Android" "$ROOT/build/rixof-release.apk"

  # Fix Godot 4.7.2 non-Gradle binary AXML bug that overwrites androidx.startup.InitializationProvider's
  # android:authorities with a duplicate ".fileprovider" (rejected by Android 15/16 / One UI 7+ PackageParser!),
  # normalize uses-feature required="false" to native TYPE_INT_BOOLEAN, 16KB-zipalign, and sign with v1+v2+v3!
  echo "=== Fixing AndroidManifest.xml (Unique Provider Authorities) + 16KB Zipalign + v1/v2/v3 Sign ==="
  BT_DIR="$(ls -d "${ANDROID_SDK_ROOT:-${HOME}/Android/Sdk}/build-tools/"* 2>/dev/null | sort -V | tail -n 1)"
  ZIPALIGN="${BT_DIR}/zipalign"
  APKSIGNER="${BT_DIR}/apksigner"
  python3 - "$ROOT/build/rixof-release.apk" "$ROOT/build/rixof-release-unaligned.apk" <<'PY'
import struct, sys, zipfile

src_apk, dst_apk = sys.argv[1:3]

def patch_axml(axml: bytes) -> bytes:
    xml_type, xml_hdr, xml_size = struct.unpack_from("<HHI", axml, 0)
    assert xml_type == 0x0003 and xml_hdr == 8 and xml_size == len(axml), "Unexpected AXML header"
    sp_type, sp_hdr, sp_size, str_cnt, style_cnt, flags, str_start, style_start = struct.unpack_from("<HHIIIIII", axml, 8)
    assert sp_type == 0x0001 and style_cnt == 0 and (flags & (1 << 8)) == 0, "Expected UTF-16LE AXML StringPool without styles"

    offsets = list(struct.unpack_from(f"<{str_cnt}I", axml, 8 + sp_hdr))
    base = 8 + str_start
    strings = []
    for off in offsets:
        p = base + off
        c_len = struct.unpack_from("<H", axml, p)[0]
        p += 2
        if c_len & 0x8000:
            c_len = ((c_len & 0x7FFF) << 16) | struct.unpack_from("<H", axml, p)[0]
            p += 2
        strings.append(axml[p:p + c_len * 2].decode("utf-16le"))

    # Inspect chunks after StringPool (in mutable bytearray so we can fix uses-feature bools too)
    rest = bytearray(axml[8 + sp_size:])
    startup_auth_idx = None
    fileprov_auth_idx = None
    pkg_name = "com.SkrinVex.Rixof"

    pos = 0
    while pos + 8 <= len(rest):
        ctype, chdr, csize = struct.unpack_from("<HHI", rest, pos)
        if ctype == 0x0102:  # RES_XML_START_ELEMENT_TYPE
            ns_i, name_i, attr_start, attr_size, attr_cnt = struct.unpack_from("<IIHHH", rest, pos + 16)
            el_name = strings[name_i] if 0 <= name_i < len(strings) else ""
            ap_base = pos + chdr + attr_start
            if el_name == "manifest":
                for k in range(attr_cnt):
                    ap = ap_base + k * attr_size
                    a_ns, a_name, a_raw, a_tsize, a_res, a_type, a_data = struct.unpack_from("<IIIHBBI", rest, ap)
                    if 0 <= a_name < len(strings) and strings[a_name] == "package" and a_type == 0x03 and 0 <= a_data < len(strings):
                        pkg_name = strings[a_data]
            elif el_name == "provider":
                prov_name = None
                auth_idx = None
                for k in range(attr_cnt):
                    ap = ap_base + k * attr_size
                    a_ns, a_name, a_raw, a_tsize, a_res, a_type, a_data = struct.unpack_from("<IIIHBBI", rest, ap)
                    an = strings[a_name] if 0 <= a_name < len(strings) else ""
                    if an == "name" and a_type == 0x03 and 0 <= a_data < len(strings):
                        prov_name = strings[a_data]
                    elif an == "authorities" and a_type == 0x03 and 0 <= a_data < len(strings):
                        auth_idx = a_data
                if prov_name == "androidx.startup.InitializationProvider":
                    startup_auth_idx = auth_idx
                elif prov_name == "androidx.core.content.FileProvider":
                    fileprov_auth_idx = auth_idx
            elif el_name == "uses-feature":
                for k in range(attr_cnt):
                    ap = ap_base + k * attr_size
                    a_ns, a_name, a_raw, a_tsize, a_res, a_type, a_data = struct.unpack_from("<IIIHBBI", rest, ap)
                    an = strings[a_name] if 0 <= a_name < len(strings) else ""
                    if an == "required" and a_type == 0x03 and 0 <= a_data < len(strings):
                        val_l = strings[a_data].strip().lower()
                        if val_l in ("false", "true"):
                            bval = 0xFFFFFFFF if val_l == "true" else 0
                            struct.pack_into("<IIIHBBI", rest, ap, a_ns, a_name, 0xFFFFFFFF, a_tsize, a_res, 0x12, bval)
        pos += csize

    if startup_auth_idx is not None:
        assert startup_auth_idx != fileprov_auth_idx, "InitializationProvider and FileProvider share string index!"
        new_auth = f"{pkg_name}.androidx-startup"
        print(f"  [AXML FIX] InitializationProvider authorities[{startup_auth_idx}]: {strings[startup_auth_idx]!r} -> {new_auth!r}")
        strings[startup_auth_idx] = new_auth
    else:
        print("  [AXML] InitializationProvider not found; skipping authority patch")

    # Rebuild UTF-16LE ResStringPool
    new_offsets = []
    str_blob = bytearray()
    for s in strings:
        new_offsets.append(len(str_blob))
        enc = s.encode("utf-16le")
        clen = len(enc) // 2
        if clen > 0x7FFF:
            str_blob.extend(struct.pack("<HH", (clen >> 16) | 0x8000, clen & 0xFFFF))
        else:
            str_blob.extend(struct.pack("<H", clen))
        str_blob.extend(enc)
        str_blob.extend(b"\x00\x00")
    while len(str_blob) % 4 != 0:
        str_blob.append(0)

    new_str_start = sp_hdr + 4 * len(strings)
    new_sp_size = new_str_start + len(str_blob)
    new_sp = bytearray()
    new_sp.extend(struct.pack("<HHIIIIII", sp_type, sp_hdr, new_sp_size, len(strings), 0, flags, new_str_start, 0))
    for off in new_offsets:
        new_sp.extend(struct.pack("<I", off))
    new_sp.extend(str_blob)

    new_xml_size = 8 + len(new_sp) + len(rest)
    return struct.pack("<HHI", xml_type, xml_hdr, new_xml_size) + bytes(new_sp) + bytes(rest)

with zipfile.ZipFile(src_apk, "r") as zin, zipfile.ZipFile(dst_apk, "w") as zout:
    for info in zin.infolist():
        if info.filename.startswith("META-INF/") and (
            info.filename.endswith((".SF", ".RSA", ".DSA", ".EC")) or info.filename == "META-INF/MANIFEST.MF"
        ):
            continue
        data = zin.read(info.filename)
        if info.filename == "AndroidManifest.xml":
            data = patch_axml(data)
        zi = zipfile.ZipInfo(info.filename, date_time=info.date_time)
        zi.compress_type = info.compress_type
        zi.external_attr = info.external_attr
        zout.writestr(zi, data)
PY
  "$ZIPALIGN" -f -P 16 4 "$ROOT/build/rixof-release-unaligned.apk" "$ROOT/build/rixof-release.apk"
  rm -f "$ROOT/build/rixof-release-unaligned.apk"
  "$APKSIGNER" sign \
    --ks "$RIXOF_KEYSTORE_PATH" \
    --ks-key-alias "$RIXOF_KEYSTORE_ALIAS" \
    --ks-pass "pass:$RIXOF_KEYSTORE_PASS" \
    --key-pass "pass:$RIXOF_KEYSTORE_PASS" \
    --v1-signing-enabled true \
    --v2-signing-enabled true \
    --v3-signing-enabled true \
    "$ROOT/build/rixof-release.apk"

  chmod 664 "$ROOT/build/rixof-release.apk"
  setfacl -m u:komari:rw "$ROOT/build/rixof-release.apk" || true
  [ -f "$ROOT/build/rixof-release.apk.idsig" ] && setfacl -m u:komari:rw "$ROOT/build/rixof-release.apk.idsig" || true

  if [ -n "$APKSIGNER" ]; then
    echo "=== Verifying APK Release Signature ==="
    "$APKSIGNER" verify --print-certs "$ROOT/build/rixof-release.apk"
  fi
  echo "=== Verifying Android Release APK Protection ==="
  python3 - "$ROOT/build/rixof-release.apk" "$PROJ/bin/libRoRGDExtension.android.template_release.arm64.so" <<'PY'
import hashlib, sys, zipfile
apk, expected_so = sys.argv[1], sys.argv[2]
expected_sha = hashlib.sha256(open(expected_so, "rb").read()).hexdigest()
with zipfile.ZipFile(apk) as zf:
    names = zf.namelist()
    so_entries = [n for n in names if "libRoRGDExtension.android.template_release.arm64.so" in n]
    has_so = bool(so_entries)
    plain_gd = [n for n in names if n.endswith(".gd")]
    print(f"APK entries={len(names)}, release_gdext={has_so}, plain_gd_files={len(plain_gd)}")
    # Check if encrypted .pck or assets are present
    pcks = [n for n in names if n.endswith(".pck")]
    print("PCK files in APK:", pcks)
    # Inspect main_pack or scripts in assets to verify GDScript source is NOT readable plaintext
    leaked = []
    for n in names:
        if n.endswith(".gdc") or n.endswith(".gd"):
            data = zf.read(n)
            if b"func _ready" in data or b"modhub_api_url" in data:
                leaked.append(n)
    print("Plaintext GDScript leaks:", leaked)
    assert has_so, "Release GDExtension .so missing!"
    apk_so_sha = hashlib.sha256(zf.read(so_entries[0])).hexdigest()
    print(f"Android release .so SHA-256: {apk_so_sha}")
    assert apk_so_sha == expected_sha, f"Stale .so in APK! apk={apk_so_sha} != built={expected_sha}"
    assert not leaked, f"Found unencrypted GDScript: {leaked}"
PY
fi

if [ "$TARGET" = "all" ] || [ "$TARGET" = "windows" ]; then
  if [ ! -f "$TMPL_DIR/windows_release_x86_64.exe" ]; then
    echo "Missing encrypted Windows template: $TMPL_DIR/windows_release_x86_64.exe" >&2
    exit 1
  fi
  echo "=== Exporting Encrypted Windows x86_64 Release ==="
  rm -rf "$ROOT/build/pc-windows" && mkdir -p "$ROOT/build/pc-windows"
  /usr/local/bin/godot4 --headless --path "$PROJ" --export-release "Windows Desktop" "$ROOT/build/pc-windows/Rixof.exe"
  echo "=== Verifying Windows Embedded PCK AES-256 Encryption, Icon & DLL ==="
  python3 - "$ROOT/build/pc-windows" <<'PY'
import os, struct, sys
win_dir = sys.argv[1]
files = sorted(os.listdir(win_dir))
print("Windows export files:", files)
assert "Rixof.exe" in files, "Missing Rixof.exe"
assert "rixof_physics.dll" in files, "Missing rixof_physics.dll"
assert not any("gdextension" in f.lower() for f in files), f"Unexpected GDExtension filename: {files}"

p = os.path.join(win_dir, "Rixof.exe")
raw = open(p, "rb").read()
# Godot embedded PCK footer ends with magic 'GDPC' and 8-byte pck size before it
assert raw[-4:] == b"GDPC", "Missing embedded GDPC footer"
pck_size = struct.unpack("<Q", raw[-12:-4])[0]
pck_start = len(raw) - pck_size - 12
# Verify PE VERSIONINFO metadata (UTF-16LE strings inside PE .rsrc before embedded PCK)
for expected in ("SkrinVex", "Rixof", "Rixof.exe"):
    assert expected.encode("utf-16le") in raw[:pck_start], f"Missing PE metadata: {expected}"
hdr = raw[pck_start:pck_start+24]
magic, ver, maj, min_, pat, flags = struct.unpack("<4sIIIII", hdr)
print(f"PCK magic={magic} fmt={ver} godot={maj}.{min_}.{pat} flags=0x{flags:x} (PACK_DIR_ENCRYPTED={bool(flags & 1)})")
assert magic == b"GDPC" and (flags & 1), "PCK directory is NOT encrypted!"
# Verify GDScript source string is NOT present anywhere in PCK payload
payload = raw[pck_start:]
assert b"func _gather_driving_inputs" not in payload, "Plaintext GDScript leaked in PCK!"
print("Verified: Rixof.exe icon/metadata (SkrinVex/Rixof), rixof_physics.dll, and AES-256 encrypted PCK!")
PY
  python3 - "$ROOT" <<'PY'
import os, sys, zipfile
root = sys.argv[1]
src = os.path.join(root, "build", "pc-windows")
dst = os.path.join(root, "build", "Rixof-Windows-x86_64.zip")
tmp = dst + ".tmp"
with zipfile.ZipFile(tmp, "w", compression=zipfile.ZIP_DEFLATED, compresslevel=6) as zf:
    for r, _, files in os.walk(src):
        for fn in sorted(files):
            full = os.path.join(r, fn)
            rel = os.path.relpath(full, src)
            zf.write(full, os.path.join("Rixof-Windows-x86_64", rel))
os.replace(tmp, dst)
print("Packed:", dst, os.path.getsize(dst), "bytes")
PY
  unzip -tq "$ROOT/build/Rixof-Windows-x86_64.zip"
  chmod 664 "$ROOT/build/Rixof-Windows-x86_64.zip"
  setfacl -R -m u:komari:rwX "$ROOT/build/pc-windows" || true
  setfacl -m u:komari:rw "$ROOT/build/Rixof-Windows-x86_64.zip" || true
fi

if [ "$TARGET" = "all" ] || [ "$TARGET" = "linux" ]; then
  if [ ! -f "$TMPL_DIR/linux_release.x86_64" ]; then
    echo "Missing encrypted Linux template: $TMPL_DIR/linux_release.x86_64" >&2
    echo "Build it with SCRIPT_AES256_ENCRYPTION_KEY set: scons platform=linuxbsd target=template_release arch=x86_64" >&2
    exit 1
  fi
  echo "=== Exporting Encrypted Linux x86_64 Release ==="
  rm -rf "$ROOT/build/pc-linux" && mkdir -p "$ROOT/build/pc-linux"
  /usr/local/bin/godot4 --headless --path "$PROJ" --export-release "Linux" "$ROOT/build/pc-linux/Rixof.x86_64"
  echo "=== Verifying Linux Embedded PCK AES-256 Encryption & Release GDExtension ==="
  python3 - "$ROOT/build/pc-linux" "$PROJ/bin/libRoRGDExtension.linux.template_release.x86_64.so" <<'PY'
import hashlib, os, struct, subprocess, sys
lin_dir, built_so = sys.argv[1:3]
files = sorted(os.listdir(lin_dir))
print("Linux export files:", files)
assert "Rixof.x86_64" in files, "Missing Rixof.x86_64"
so_name = "libRoRGDExtension.linux.template_release.x86_64.so"
assert so_name in files, f"Missing {so_name}"
so_path = os.path.join(lin_dir, so_name)
assert hashlib.sha256(open(so_path, "rb").read()).digest() == hashlib.sha256(open(built_so, "rb").read()).digest(), "Stale GDExtension .so in Linux export"
finfo = subprocess.run(["file", "-b", so_path], capture_output=True, text=True).stdout
assert "debug_info" not in finfo and "not stripped" not in finfo, f"Linux GDExtension is not a stripped release build: {finfo}"
raw = open(os.path.join(lin_dir, "Rixof.x86_64"), "rb").read()
assert raw[-4:] == b"GDPC", "Missing embedded GDPC footer"
pck_size = struct.unpack("<Q", raw[-12:-4])[0]
pck_start = len(raw) - pck_size - 12
magic, ver, maj, min_, pat, flags = struct.unpack("<4sIIIII", raw[pck_start:pck_start + 24])
print(f"PCK magic={magic} fmt={ver} godot={maj}.{min_}.{pat} flags=0x{flags:x}")
assert magic == b"GDPC" and (flags & 1), "PCK directory is NOT encrypted!"
assert b"func _gather_driving_inputs" not in raw[pck_start:], "Plaintext GDScript leaked in PCK!"
print(f"Verified: encrypted PCK + stripped release GDExtension ({os.path.getsize(so_path) / 1048576:.1f} MB)")
PY
  python3 - "$ROOT" <<'PY'
import os, sys, zipfile
root = sys.argv[1]
src = os.path.join(root, "build", "pc-linux")
dst = os.path.join(root, "build", "Rixof-Linux-x86_64.zip")
tmp = dst + ".tmp"
with zipfile.ZipFile(tmp, "w", compression=zipfile.ZIP_DEFLATED, compresslevel=6) as zf:
    for r, _, files in os.walk(src):
        for fn in sorted(files):
            full = os.path.join(r, fn)
            zi = zipfile.ZipInfo.from_file(full, os.path.join("Rixof-Linux-x86_64", os.path.relpath(full, src)))
            zi.compress_type = zipfile.ZIP_DEFLATED
            # keep the executable bit for Rixof.x86_64 inside the ZIP
            with open(full, "rb") as fh:
                zf.writestr(zi, fh.read(), compresslevel=6)
os.replace(tmp, dst)
print("Packed:", dst, os.path.getsize(dst), "bytes")
PY
  unzip -tq "$ROOT/build/Rixof-Linux-x86_64.zip"
  chmod 664 "$ROOT/build/Rixof-Linux-x86_64.zip"
  setfacl -m u:komari:rw "$ROOT/build/Rixof-Linux-x86_64.zip" || true
fi

echo "=== ENCRYPTED RELEASE EXPORT COMPLETE ==="
