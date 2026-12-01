#!/usr/bin/env bash
# Exports AES-256 encrypted Release builds (Android arm64 signed APK + Windows x86_64 Release ZIP)
# using custom compiled Godot 4.7.2 templates with baked-in SCRIPT_AES256_ENCRYPTION_KEY.
# Secrets are loaded strictly from /home/komari/.rixof_secrets/ and NEVER persisted in export_presets.cfg or Git.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PROJ="$ROOT/godot_project"
PRESETS="$PROJ/export_presets.cfg"
SECRETS_ENV="${RIXOF_SECRETS_ENV:-/home/komari/.rixof_secrets/release.env}"
TMPL_DIR="${RIXOF_ENCRYPTED_TEMPLATES:-/home/komari/.local/share/godot/export_templates/4.7.2.stable-encrypted}"
TARGET="${1:-all}" # all | android | windows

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

BACKUP_PRESETS="$(mktemp /tmp/export_presets_bak.XXXXXX)"
cp -a "$PRESETS" "$BACKUP_PRESETS"
cleanup() {
  if [ -f "$BACKUP_PRESETS" ]; then
    cp -f "$BACKUP_PRESETS" "$PRESETS"
    rm -f "$BACKUP_PRESETS"
  fi
}
trap cleanup EXIT

# Inject custom encrypted templates, AES-256 key, and Android release keystore ONLY during export
python3 - "$PRESETS" "$TMPL_DIR" "$PCK_KEY" "$RIXOF_KEYSTORE_PATH" "$RIXOF_KEYSTORE_ALIAS" "$RIXOF_KEYSTORE_PASS" <<'PY'
import re, sys

presets_path, tmpl_dir, pck_key, ks_path, ks_alias, ks_pass = sys.argv[1:7]
txt = open(presets_path, "r", encoding="utf-8").read()

# Split into sections preserving order
sections = re.split(r'(?m)^(\[[^\]]+\])\s*$', txt)
out = [sections[0]]
i = 1
while i < len(sections):
    hdr = sections[i]
    body = sections[i + 1] if i + 1 < len(sections) else ""
    i += 2

    def set_kv(b, key, val):
        pat = re.compile(rf'(?m)^{re.escape(key)}=.*$')
        line = f'{key}={val}'
        if pat.search(b):
            return pat.sub(lambda _: line, b, count=1)
        return b.rstrip() + "\n" + line + "\n"

    if hdr in ("[preset.0]", "[preset.2]"):
        body = set_kv(body, "encrypt_pck", "true")
        body = set_kv(body, "encrypt_directory", "true")
        body = set_kv(body, "encryption_include_filters", '"*"')
        body = set_kv(body, "encryption_exclude_filters", '""')
        body = set_kv(body, "encryption_key", f'"{pck_key}"')
        body = set_kv(body, "script_export_mode", "2")
        if hdr == "[preset.0]":
            body = set_kv(body, "export_path", '"../build/rixof-release.apk"')
    elif hdr == "[preset.0.options]":
        body = set_kv(body, "custom_template/release", f'"{tmpl_dir}/android_release.apk"')
        body = set_kv(body, "keystore/release", f'"{ks_path}"')
        body = set_kv(body, "keystore/release_user", f'"{ks_alias}"')
        body = set_kv(body, "keystore/release_password", f'"{ks_pass}"')
    elif hdr == "[preset.2.options]":
        body = set_kv(body, "custom_template/release", f'"{tmpl_dir}/windows_release_x86_64.exe"')

    out.append(hdr + "\n" + body)

open(presets_path, "w", encoding="utf-8").write("".join(out))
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
  chmod 664 "$ROOT/build/rixof-release.apk"
  setfacl -m u:komari:rw "$ROOT/build/rixof-release.apk" || true
  [ -f "$ROOT/build/rixof-release.apk.idsig" ] && setfacl -m u:komari:rw "$ROOT/build/rixof-release.apk.idsig" || true

  APKSIGNER="$(find "${ANDROID_SDK_ROOT:-/home/komari/Android/Sdk}/build-tools" -name apksigner -type f 2>/dev/null | head -n 1 || true)"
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
# Verify PE VERSIONINFO metadata (UTF-16LE strings inside .rsrc)
for expected in ("SkrinVex", "Rixof", "Rixof.exe"):
    assert expected.encode("utf-16le") in raw[:len(raw)//2], f"Missing PE metadata: {expected}"
# Godot embedded PCK footer ends with magic 'GDPC' and 8-byte pck size before it
assert raw[-4:] == b"GDPC", "Missing embedded GDPC footer"
pck_size = struct.unpack("<Q", raw[-12:-4])[0]
pck_start = len(raw) - pck_size - 12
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

echo "=== ENCRYPTED RELEASE EXPORT COMPLETE ==="
