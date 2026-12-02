#!/usr/bin/env python3
"""
Rixof Telegram + Yandex Cloud KZ S3 Release Delivery CLI.

Features:
- Uploads release builds (Android APK, Windows ZIP, Linux ZIP) to Yandex Cloud KZ S3
  overwriting stable latest keys (`releases/latest/Rixof-Android.apk`, etc.).
- Verifies EVERY uploaded file via unauthenticated public HTTP HEAD (200 OK + exact byte size)
  BEFORE sending to Telegram.
- Supports pretty download URL aliases via RELEASE_PUBLIC_BASE_URL / RELEASE_ANDROID_URL /
  RELEASE_WINDOWS_URL / RELEASE_LINUX_URL (verifying redirect target & size).
- Automatically builds and sends a ready-to-forward release post in Telegram with your
  release notes + auto-populated verified download links (zero manual link copy-paste!).

Security model:
- Telegram secrets live strictly in /home/komari/.rixof_secrets/telegram.env (never in Git).
- S3 secrets are read from env vars, /home/komari/.rixof_secrets/s3_releases.env, or
  /home/komari/projects/rixof/rixof-modhub/deploy/.env (never in Git).
- Delivery is strictly locked to private chat with TG_ALLOWED_USERNAME (SkrinVex).

Usage:
  python3 scripts/send_builds_tg.py all --caption "Что нового: ..."
  python3 scripts/send_builds_tg.py all --notes-file release_notes.txt
  python3 scripts/send_builds_tg.py apk
  python3 scripts/send_builds_tg.py windows
  python3 scripts/send_builds_tg.py all --s3-only
  python3 scripts/send_builds_tg.py all --no-s3
  python3 scripts/send_builds_tg.py --check
"""

import argparse
import datetime
import hashlib
import hmac
import http.client
import json
import os
import re
import ssl
import subprocess
import sys
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
DEFAULT_ENV_PATH = Path(os.environ.get("RIXOF_TG_ENV", "/home/komari/.rixof_secrets/telegram.env"))
DEFAULT_S3_ENV_CANDIDATES = [
    Path(os.environ.get("RIXOF_S3_ENV", "/home/komari/.rixof_secrets/s3_releases.env")),
    Path("/home/komari/projects/rixof/rixof-modhub/deploy/.env"),
]
DEFAULT_APK = ROOT / "build" / "rixof-release.apk"
DEFAULT_WIN = ROOT / "build" / "Rixof-Windows-x86_64.zip"
DEFAULT_LINUX = ROOT / "build" / "Rixof-Linux-x86_64.zip"
DEFAULT_SPLASH_PHOTO = ROOT / "godot_project" / "assets" / "ui" / "splash_rixof.png"
CLOUD_API_LIMIT_BYTES = 50 * 1024 * 1024


def read_app_version() -> str:
    pg = ROOT / "godot_project" / "project.godot"
    if pg.is_file():
        m = re.search(r'^config/version="([^"]+)"', pg.read_text(encoding="utf-8"), re.MULTILINE)
        if m:
            return m.group(1).strip()
    return "1.2"


def load_env(path: Path, required: bool = True) -> dict:
    if not path.is_file():
        if required:
            raise FileNotFoundError(f"Missing env file: {path}")
        return {}
    cfg = {}
    for raw in path.read_text(encoding="utf-8").splitlines():
        line = raw.strip()
        if not line or line.startswith("#") or "=" not in line:
            continue
        k, v = line.split("=", 1)
        k = k.strip()
        v = v.strip()
        if len(v) >= 2 and v[0] == v[-1] and v[0] in ("'", '"'):
            v = v[1:-1]
        cfg[k] = v
    return cfg


def load_s3_config() -> dict:
    merged: dict = {}
    for cand in reversed(DEFAULT_S3_ENV_CANDIDATES):
        merged.update(load_env(cand, required=False))
    # Explicit process env vars always take highest priority
    for k in (
        "MIRROR_S3_ENDPOINT", "MIRROR_S3_REGION", "MIRROR_S3_BUCKET",
        "MIRROR_S3_ACCESS_KEY", "MIRROR_S3_SECRET_KEY", "MIRROR_S3_USE_PATH_STYLE",
        "RELEASE_S3_PREFIX", "RELEASE_PUBLIC_BASE_URL",
        "RELEASE_ANDROID_URL", "RELEASE_WINDOWS_URL", "RELEASE_LINUX_URL",
    ):
        if os.environ.get(k):
            merged[k] = os.environ[k].strip()

    endpoint = merged.get("MIRROR_S3_ENDPOINT", "https://storage.yandexcloud.kz").strip().rstrip("/")
    region = merged.get("MIRROR_S3_REGION", "kz1").strip()
    bucket = merged.get("MIRROR_S3_BUCKET", "").strip()
    access_key = merged.get("MIRROR_S3_ACCESS_KEY", "").strip()
    secret_key = merged.get("MIRROR_S3_SECRET_KEY", "").strip()
    prefix = merged.get("RELEASE_S3_PREFIX", "releases/latest").strip().strip("/")
    pub_base = merged.get("RELEASE_PUBLIC_BASE_URL", "").strip().rstrip("/")
    if not pub_base and endpoint and bucket:
        pub_base = f"{endpoint}/{bucket}/{prefix}" if prefix else f"{endpoint}/{bucket}"

    return {
        "enabled": bool(endpoint and bucket and access_key and secret_key),
        "endpoint": endpoint,
        "region": region,
        "bucket": bucket,
        "access_key": access_key,
        "secret_key": secret_key,
        "prefix": prefix,
        "public_base_url": pub_base,
        "aliases": {
            "android": merged.get("RELEASE_ANDROID_URL", "").strip(),
            "windows": merged.get("RELEASE_WINDOWS_URL", "").strip(),
            "linux": merged.get("RELEASE_LINUX_URL", "").strip(),
        },
    }


def save_env_key(path: Path, key: str, value: str) -> None:
    lines = path.read_text(encoding="utf-8").splitlines() if path.is_file() else []
    pat = re.compile(rf"^\s*{re.escape(key)}\s*=")
    new_line = f'{key}="{value}"'
    replaced = False
    out = []
    for line in lines:
        if pat.match(line):
            out.append(new_line)
            replaced = True
        else:
            out.append(line)
    if not replaced:
        out.append(new_line)
    path.write_text("\n".join(out) + "\n", encoding="utf-8")
    try:
        os.chmod(path, 0o600)
    except OSError:
        pass


def sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(1024 * 1024), b""):
            h.update(chunk)
    return h.hexdigest()


def sha256_short(path: Path) -> str:
    return sha256_file(path)[:12]


def classify_artifact(file_path: Path) -> tuple[str, str, str, str]:
    """Returns (platform_key, display_label, stable_s3_filename, content_type)."""
    low = file_path.name.lower()
    if low.endswith(".apk"):
        return ("android", "Android (APK)", "Rixof-Android.apk", "application/vnd.android.package-archive")
    if "windows" in low or low.endswith(".exe"):
        return ("windows", "Windows (x64)", "Rixof-Windows-x86_64.zip", "application/zip")
    if "linux" in low:
        return ("linux", "Linux (x64)", "Rixof-Linux-x86_64.zip", "application/zip")
    return ("file", file_path.name, file_path.name, "application/octet-stream")


def _sigv4_hmac(key: bytes, msg: str) -> bytes:
    return hmac.new(key, msg.encode("utf-8"), hashlib.sha256).digest()


def s3_upload_and_verify(s3cfg: dict, file_path: Path) -> dict:
    """Streams file to Yandex Cloud KZ S3 using AWS SigV4 (UNSIGNED-PAYLOAD) and verifies public URL."""
    if not s3cfg.get("enabled"):
        raise RuntimeError("S3 release upload is not configured (missing MIRROR_S3_BUCKET / keys).")
    if not file_path.is_file():
        raise FileNotFoundError(f"Build artifact not found: {file_path}")

    platform_key, display_label, s3_filename, content_type = classify_artifact(file_path)
    size_bytes = file_path.stat().st_size
    size_mb = size_bytes / (1024.0 * 1024.0)
    prefix = s3cfg["prefix"]
    obj_key = f"{prefix}/{s3_filename}" if prefix else s3_filename

    parsed = urllib.parse.urlparse(s3cfg["endpoint"])
    use_tls = parsed.scheme.lower() == "https"
    host = parsed.hostname or ""
    port = parsed.port or (443 if use_tls else 80)
    host_header = host if ((use_tls and port == 443) or (not use_tls and port == 80)) else f"{host}:{port}"

    canonical_uri = "/" + urllib.parse.quote(f"{s3cfg['bucket']}/{obj_key}", safe="/-_.~")
    now = datetime.datetime.now(datetime.timezone.utc)
    amz_date = now.strftime("%Y%m%dT%H%M%SZ")
    date_stamp = now.strftime("%Y%m%d")
    region = s3cfg["region"]
    payload_hash = "UNSIGNED-PAYLOAD"

    canonical_headers = (
        f"content-type:{content_type}\n"
        f"host:{host_header}\n"
        f"x-amz-content-sha256:{payload_hash}\n"
        f"x-amz-date:{amz_date}\n"
    )
    signed_headers = "content-type;host;x-amz-content-sha256;x-amz-date"
    canonical_request = "\n".join([
        "PUT",
        canonical_uri,
        "",
        canonical_headers,
        signed_headers,
        payload_hash,
    ])
    scope = f"{date_stamp}/{region}/s3/aws4_request"
    string_to_sign = "\n".join([
        "AWS4-HMAC-SHA256",
        amz_date,
        scope,
        hashlib.sha256(canonical_request.encode("utf-8")).hexdigest(),
    ])
    k_date = _sigv4_hmac(("AWS4" + s3cfg["secret_key"]).encode("utf-8"), date_stamp)
    k_region = _sigv4_hmac(k_date, region)
    k_service = _sigv4_hmac(k_region, "s3")
    k_signing = _sigv4_hmac(k_service, "aws4_request")
    signature = hmac.new(k_signing, string_to_sign.encode("utf-8"), hashlib.sha256).hexdigest()

    auth_header = (
        f"AWS4-HMAC-SHA256 Credential={s3cfg['access_key']}/{scope}, "
        f"SignedHeaders={signed_headers}, Signature={signature}"
    )

    print(f"[S3] Uploading {file_path.name} ({size_mb:.1f} MB) -> s3://{s3cfg['bucket']}/{obj_key} ...")
    conn = (
        http.client.HTTPSConnection(host, port, timeout=600, context=ssl.create_default_context())
        if use_tls else
        http.client.HTTPConnection(host, port, timeout=600)
    )
    try:
        conn.putrequest("PUT", canonical_uri, skip_host=True)
        conn.putheader("Host", host_header)
        conn.putheader("Content-Type", content_type)
        conn.putheader("Content-Length", str(size_bytes))
        conn.putheader("Cache-Control", "no-cache, must-revalidate")
        conn.putheader("X-Amz-Content-Sha256", payload_hash)
        conn.putheader("X-Amz-Date", amz_date)
        conn.putheader("Authorization", auth_header)
        conn.endheaders()

        sent = 0
        with file_path.open("rb") as f:
            while True:
                buf = f.read(1024 * 1024)
                if not buf:
                    break
                conn.send(buf)
                sent += len(buf)
        resp = conn.getresponse()
        body = resp.read().decode("utf-8", errors="replace")
        if resp.status not in (200, 201, 204):
            raise RuntimeError(f"S3 PUT failed ({resp.status}): {body[:400]}")
    finally:
        conn.close()

    direct_url = f"{s3cfg['public_base_url']}/{urllib.parse.quote(s3_filename, safe='-_.~')}"
    alias_url = s3cfg.get("aliases", {}).get(platform_key, "").strip()
    public_url = alias_url if alias_url else direct_url

    # Strict live verification: verify object is publicly downloadable and exact byte size matches!
    verify_target = public_url
    req = urllib.request.Request(verify_target, method="HEAD", headers={"User-Agent": "Rixof-Release-Verifier/1.0"})
    try:
        with urllib.request.urlopen(req, timeout=20) as r:
            cl = int(r.headers.get("Content-Length", "0") or "0")
            if r.status != 200 or cl != size_bytes:
                raise RuntimeError(
                    f"Public S3 verification mismatch for {verify_target}: "
                    f"status={r.status}, remote_bytes={cl}, local_bytes={size_bytes}"
                )
    except urllib.error.HTTPError as e:
        raise RuntimeError(f"Public S3 verification failed for {verify_target}: HTTP {e.code}") from e

    print(f"[S3] Verified OK ({size_mb:.1f} MB): {public_url}")
    return {
        "platform": platform_key,
        "label": display_label,
        "filename": file_path.name,
        "s3_key": obj_key,
        "size_bytes": size_bytes,
        "size_mb": size_mb,
        "sha256_short": sha256_short(file_path),
        "direct_url": direct_url,
        "public_url": public_url,
    }


def api_json(base_url: str, token: str, method: str, params: dict | None = None, timeout: int = 30, api_key: str = "") -> dict:
    url = f"{base_url.rstrip('/')}/bot{token}/{method}"
    data = urllib.parse.urlencode(params).encode("utf-8") if params else None
    headers = {}
    if api_key and "api.telegram.org" not in base_url.lower():
        headers["X-Rixof-Bot-Key"] = api_key
    req = urllib.request.Request(url, data=data, headers=headers)
    try:
        with urllib.request.urlopen(req, timeout=timeout) as resp:
            return json.loads(resp.read().decode("utf-8"))
    except urllib.error.HTTPError as e:
        body = e.read().decode("utf-8", errors="replace")
        try:
            return json.loads(body)
        except Exception:
            return {"ok": False, "error_code": e.code, "description": body}
    except Exception as e:
        return {"ok": False, "description": str(e)}


def resolve_and_verify_chat_id(cfg: dict, env_path: Path) -> str:
    base_url = cfg.get("TG_BOT_API_URL", "https://api.telegram.org").strip().rstrip("/")
    api_key = cfg.get("TG_BOT_API_KEY", "").strip()
    token = cfg.get("TG_BOT_TOKEN", "").strip()
    allowed_user = cfg.get("TG_ALLOWED_USERNAME", "SkrinVex").strip().lstrip("@").lower()
    chat_id = cfg.get("TG_CHAT_ID", "").strip()

    if not token:
        raise RuntimeError("TG_BOT_TOKEN is empty in telegram.env")
    if not allowed_user:
        raise RuntimeError("TG_ALLOWED_USERNAME must be set (e.g. SkrinVex)")

    if not chat_id:
        upd = api_json(base_url, token, "getUpdates", {"limit": 50}, api_key=api_key)
        if not upd.get("ok"):
            raise RuntimeError(f"getUpdates failed on {base_url}: {upd.get('description', upd)}")
        for item in reversed(upd.get("result", [])):
            msg = item.get("message") or item.get("edited_message") or {}
            chat = msg.get("chat") or {}
            frm = msg.get("from") or {}
            uname = (chat.get("username") or frm.get("username") or "").lstrip("@").lower()
            if chat.get("type") == "private" and uname == allowed_user and chat.get("id"):
                chat_id = str(chat["id"])
                save_env_key(env_path, "TG_CHAT_ID", chat_id)
                print(f"[TG] Discovered & saved private chat_id={chat_id} for @{allowed_user}")
                break
        if not chat_id:
            me = api_json(base_url, token, "getMe", api_key=api_key)
            bot_u = (me.get("result") or {}).get("username", "bot")
            raise RuntimeError(
                f"No private message from @{allowed_user} found yet. "
                f"Please send /start to @{bot_u} from @{allowed_user} and re-run."
            )

    chk = api_json(base_url, token, "getChat", {"chat_id": chat_id}, api_key=api_key)
    if not chk.get("ok"):
        raise RuntimeError(f"getChat({chat_id}) failed: {chk.get('description', chk)}")
    chat_obj = chk.get("result") or {}
    actual_user = str(chat_obj.get("username") or "").lstrip("@").lower()
    actual_type = str(chat_obj.get("type") or "")
    if actual_type != "private" or actual_user != allowed_user:
        raise PermissionError(
            f"BLOCKED: chat_id={chat_id} belongs to @{actual_user} (type={actual_type}), "
            f"expected private chat with @{allowed_user}!"
        )
    return chat_id


def send_file(
    base_url: str,
    token: str,
    chat_id: str,
    file_path: Path,
    app_version: str = "",
    api_key: str = "",
    s3_info: dict | None = None,
) -> None:
    if not file_path.is_file():
        raise FileNotFoundError(f"Build artifact not found: {file_path}")
    size_bytes = file_path.stat().st_size
    size_mb = size_bytes / (1024.0 * 1024.0)

    is_cloud = "api.telegram.org" in base_url.lower()
    if is_cloud and size_bytes > CLOUD_API_LIMIT_BYTES:
        raise RuntimeError(
            f"File '{file_path.name}' is {size_mb:.1f} MB, which exceeds public api.telegram.org 50 MB limit.\n"
            f"Configure your Dokploy local Telegram Bot API URL first:\n"
            f"  python3 scripts/send_builds_tg.py --set-api-url <YOUR_LOCAL_BOT_API_URL> --logout-cloud"
        )

    _, display_label, _, _ = classify_artifact(file_path)
    ver_s = f" {app_version}" if app_version else ""
    caption = f"Rixof{ver_s} — {display_label}"

    url = f"{base_url.rstrip('/')}/bot{token}/sendDocument"
    cmd = [
        "curl", "-sS", "--fail-with-body",
        "--max-time", "900",
        "-X", "POST", url,
    ]
    if api_key and not is_cloud:
        cmd.extend(["-H", f"X-Rixof-Bot-Key: {api_key}"])
    cmd.extend([
        "-F", f"chat_id={chat_id}",
        "-F", f"caption={caption}",
        "-F", f"document=@{file_path}",
    ])
    print(f"[TG] Uploading {file_path.name} ({size_mb:.1f} MB) via {base_url} ...")
    proc = subprocess.run(cmd, capture_output=True, text=True)
    raw = proc.stdout.strip() or proc.stderr.strip()
    try:
        resp = json.loads(proc.stdout)
    except Exception:
        resp = {"ok": False, "description": raw}
    if proc.returncode != 0 or not resp.get("ok"):
        raise RuntimeError(f"sendDocument failed for {file_path.name}: {resp.get('description', raw)}")
    msg_id = (resp.get("result") or {}).get("message_id")
    print(f"[TG] Sent {file_path.name} successfully (message_id={msg_id})!")


def send_photo_post(
    base_url: str,
    token: str,
    chat_id: str,
    photo_path: Path,
    caption: str,
    api_key: str = "",
) -> None:
    is_cloud = "api.telegram.org" in base_url.lower()
    url = f"{base_url.rstrip('/')}/bot{token}/sendPhoto"
    cmd = [
        "curl", "-sS", "--fail-with-body",
        "--max-time", "120",
        "-X", "POST", url,
    ]
    if api_key and not is_cloud:
        cmd.extend(["-H", f"X-Rixof-Bot-Key: {api_key}"])
    cmd.extend([
        "-F", f"chat_id={chat_id}",
        "-F", f"photo=@{photo_path}",
    ])
    if caption:
        cmd.extend(["-F", f"caption={caption}"])
    proc = subprocess.run(cmd, capture_output=True, text=True)
    raw = proc.stdout.strip() or proc.stderr.strip()
    try:
        resp = json.loads(proc.stdout)
    except Exception:
        resp = {"ok": False, "description": raw}
    if proc.returncode != 0 or not resp.get("ok"):
        raise RuntimeError(f"sendPhoto failed: {resp.get('description', raw)}")
    msg_id = (resp.get("result") or {}).get("message_id")
    print(f"[TG] Sent release post with splash banner (message_id={msg_id})!")


def send_release_summary_message(
    base_url: str,
    token: str,
    chat_id: str,
    notes_text: str,
    uploaded_infos: list[dict],
    app_version: str = "",
    photo_path: Path | None = None,
    api_key: str = "",
) -> None:
    parts: list[str] = []
    if notes_text.strip():
        parts.append(notes_text.strip())
    if uploaded_infos:
        ver_s = f" {app_version}" if app_version else ""
        link_lines = [f"Скачать Rixof{ver_s}:"]
        for info in uploaded_infos:
            link_lines.append(f"• {info['label']}: {info['public_url']}")
        parts.append("\n".join(link_lines))
    text = "\n\n".join(parts).strip()
    if not text and (photo_path is None or not photo_path.is_file()):
        return

    # Attach stylish splash banner directly to the channel-ready release post!
    if photo_path is not None and photo_path.is_file():
        if len(text) <= 1024:
            send_photo_post(base_url, token, chat_id, photo_path, text, api_key=api_key)
            return
        # Fallback if text exceeds Telegram's 1024-char photo caption limit
        send_photo_post(base_url, token, chat_id, photo_path, "", api_key=api_key)

    resp = api_json(
        base_url,
        token,
        "sendMessage",
        {
            "chat_id": chat_id,
            "text": text,
            "disable_web_page_preview": "true",
        },
        timeout=30,
        api_key=api_key,
    )
    if not resp.get("ok"):
        raise RuntimeError(f"sendMessage failed: {resp.get('description', resp)}")
    msg_id = (resp.get("result") or {}).get("message_id")
    print(f"[TG] Sent clean release post (message_id={msg_id})!")


def main() -> int:
    ap = argparse.ArgumentParser(description="Upload Rixof builds to Yandex Cloud KZ S3 & send to @SkrinVex via Telegram.")
    ap.add_argument("targets", nargs="*", help="Targets: all | apk | windows | linux | <file paths>")
    ap.add_argument("--caption", default="", help="Optional release notes text")
    ap.add_argument("--notes-file", default="", help="Optional path to UTF-8 text file with full release notes")
    ap.add_argument("--photo", default="", help="Optional banner image path for release post (defaults to splash_rixof.png)")
    ap.add_argument("--no-photo", action="store_true", help="Send release post without banner image")
    ap.add_argument("--no-s3", action="store_true", help="Skip uploading builds to Yandex Cloud KZ S3")
    ap.add_argument("--s3-only", action="store_true", help="Only upload & verify builds in Yandex Cloud KZ S3 (no Telegram)")
    ap.add_argument("--set-api-url", default="", help="Save local Dokploy Bot API URL into telegram.env")
    ap.add_argument("--logout-cloud", action="store_true", help="Call logOut on public api.telegram.org before switching to local Bot API")
    ap.add_argument("--check", action="store_true", help="Check Bot API status, S3 release mirror config, and build files")
    args = ap.parse_args()

    s3cfg = load_s3_config()
    notes_text = args.caption
    if args.notes_file:
        notes_text = Path(args.notes_file).read_text(encoding="utf-8").strip()

    env_path = DEFAULT_ENV_PATH
    cfg = load_env(env_path, required=not args.s3_only)

    if args.logout_cloud:
        token = cfg.get("TG_BOT_TOKEN", "").strip()
        r = api_json("https://api.telegram.org", token, "logOut")
        print(f"[TG] Cloud api.telegram.org logOut -> {r}")

    if args.set_api_url:
        clean_url = args.set_api_url.strip().rstrip("/")
        save_env_key(env_path, "TG_BOT_API_URL", clean_url)
        cfg["TG_BOT_API_URL"] = clean_url
        print(f"[TG] Updated TG_BOT_API_URL={clean_url} in {env_path}")

    base_url = cfg.get("TG_BOT_API_URL", "https://api.telegram.org").strip().rstrip("/")
    api_key = cfg.get("TG_BOT_API_KEY", "").strip()
    token = cfg.get("TG_BOT_TOKEN", "").strip()

    if args.check:
        if token:
            me = api_json(base_url, token, "getMe", api_key=api_key)
            print(f"[TG] Endpoint: {base_url}")
            print(f"[TG] getMe: {me}")
            if me.get("ok"):
                try:
                    cid = resolve_and_verify_chat_id(cfg, env_path)
                    print(f"[TG] Verified recipient: @{cfg.get('TG_ALLOWED_USERNAME')} (chat_id={cid})")
                except Exception as e:
                    print(f"[TG] Recipient check: {e}")
        print(
            f"[S3] Enabled={s3cfg['enabled']} endpoint={s3cfg['endpoint']} "
            f"bucket={s3cfg['bucket']} prefix={s3cfg['prefix']} public_base={s3cfg['public_base_url']}"
        )
        for p in (DEFAULT_APK, DEFAULT_WIN, DEFAULT_LINUX):
            if p.is_file():
                print(f"[BUILD] {p.name}: {p.stat().st_size / (1024*1024):.1f} MB ({p})")
            else:
                print(f"[BUILD] MISSING: {p}")
        return 0

    if not args.targets:
        if args.set_api_url or args.logout_cloud:
            return 0
        ap.print_help()
        return 1

    files: list[Path] = []
    for t in args.targets:
        tl = t.lower()
        if tl == "all":
            files.extend([DEFAULT_APK, DEFAULT_WIN])
        elif tl == "apk":
            files.append(DEFAULT_APK)
        elif tl in ("win", "windows", "zip"):
            files.append(DEFAULT_WIN)
        elif tl == "linux":
            files.append(DEFAULT_LINUX)
        else:
            files.append(Path(t))

    # 1. Upload & strictly verify every artifact in Yandex Cloud KZ S3 FIRST
    s3_results: dict[Path, dict] = {}
    uploaded_infos: list[dict] = []
    if not args.no_s3 and s3cfg.get("enabled"):
        for fp in files:
            info = s3_upload_and_verify(s3cfg, fp)
            s3_results[fp] = info
            uploaded_infos.append(info)
    elif not args.no_s3:
        print("[S3] Skipped (MIRROR_S3_BUCKET / keys not configured)")

    if args.s3_only:
        return 0

    # 2. Send clean release post (with splash banner + verified download links) & build files to Telegram
    app_ver = read_app_version()
    banner_path: Path | None = None
    if not args.no_photo:
        cand_photo = Path(args.photo) if args.photo else DEFAULT_SPLASH_PHOTO
        if cand_photo.is_file():
            banner_path = cand_photo

    chat_id = resolve_and_verify_chat_id(cfg, env_path)
    if uploaded_infos or notes_text.strip():
        send_release_summary_message(
            base_url,
            token,
            chat_id,
            notes_text,
            uploaded_infos,
            app_version=app_ver,
            photo_path=banner_path,
            api_key=api_key,
        )
    for fp in files:
        send_file(base_url, token, chat_id, fp, app_version=app_ver, api_key=api_key, s3_info=s3_results.get(fp))
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except Exception as exc:
        print(f"[TG ERROR] {exc}", file=sys.stderr)
        sys.exit(1)
