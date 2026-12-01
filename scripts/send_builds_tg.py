#!/usr/bin/env python3
"""
Rixof Telegram Build Delivery CLI (supports Local Telegram Bot API up to 2 GB).

Security model:
- Secrets live strictly in /home/komari/.rixof_secrets/telegram.env (never in Git).
- Delivery is strictly locked to private chat with TG_ALLOWED_USERNAME (SkrinVex).
- Before EVERY file upload, getChat(chat_id) is checked to verify username == SkrinVex
  and chat.type == "private".

Usage:
  python3 scripts/send_builds_tg.py all [--caption "Update notes"]
  python3 scripts/send_builds_tg.py apk
  python3 scripts/send_builds_tg.py windows
  python3 scripts/send_builds_tg.py linux
  python3 scripts/send_builds_tg.py /path/to/file1 [/path/to/file2 ...]
  python3 scripts/send_builds_tg.py --set-api-url http://127.0.0.1:8081 [--logout-cloud]
  python3 scripts/send_builds_tg.py --check
"""

import argparse
import datetime
import hashlib
import json
import os
import re
import subprocess
import sys
import urllib.parse
import urllib.request
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
DEFAULT_ENV_PATH = Path(os.environ.get("RIXOF_TG_ENV", "/home/komari/.rixof_secrets/telegram.env"))
DEFAULT_APK = ROOT / "build" / "rixof-release.apk"
DEFAULT_WIN = ROOT / "build" / "Rixof-Windows-x86_64.zip"
DEFAULT_LINUX = ROOT / "build" / "Rixof-Linux-x86_64.zip"
CLOUD_API_LIMIT_BYTES = 50 * 1024 * 1024


def load_env(path: Path) -> dict:
    if not path.is_file():
        raise FileNotFoundError(f"Missing Telegram secrets file: {path}")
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

    # Discover private chat_id from getUpdates if not cached yet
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

    # Strict pre-flight verification before EVERY delivery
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


def sha256_short(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(1024 * 1024), b""):
            h.update(chunk)
    return h.hexdigest()[:12]


def send_file(base_url: str, token: str, chat_id: str, file_path: Path, custom_caption: str = "", api_key: str = "") -> None:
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

    mtime = datetime.datetime.fromtimestamp(file_path.stat().st_mtime).strftime("%Y-%m-%d %H:%M")
    digest = sha256_short(file_path)
    caption = f"Rixof: {file_path.name}\nSize: {size_mb:.1f} MB | Built: {mtime} | SHA256: {digest}"
    if custom_caption:
        caption = f"{custom_caption}\n\n{caption}"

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


def main() -> int:
    ap = argparse.ArgumentParser(description="Send Rixof APK / Windows ZIP builds to @SkrinVex via Telegram Bot API.")
    ap.add_argument("targets", nargs="*", help="Targets: all | apk | windows | linux | <file paths>")
    ap.add_argument("--caption", default="", help="Optional release notes prepended to file caption")
    ap.add_argument("--set-api-url", default="", help="Save local Dokploy Bot API URL into telegram.env")
    ap.add_argument("--logout-cloud", action="store_true", help="Call logOut on public api.telegram.org before switching to local Bot API")
    ap.add_argument("--check", action="store_true", help="Check Bot API status, @SkrinVex chat binding, and build files")
    args = ap.parse_args()

    env_path = DEFAULT_ENV_PATH
    cfg = load_env(env_path)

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
        me = api_json(base_url, token, "getMe", api_key=api_key)
        print(f"[TG] Endpoint: {base_url}")
        print(f"[TG] getMe: {me}")
        if me.get("ok"):
            try:
                cid = resolve_and_verify_chat_id(cfg, env_path)
                print(f"[TG] Verified recipient: @{cfg.get('TG_ALLOWED_USERNAME')} (chat_id={cid})")
            except Exception as e:
                print(f"[TG] Recipient check: {e}")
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

    chat_id = resolve_and_verify_chat_id(cfg, env_path)
    for fp in files:
        send_file(base_url, token, chat_id, fp, args.caption, api_key=api_key)
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except Exception as exc:
        print(f"[TG ERROR] {exc}", file=sys.stderr)
        sys.exit(1)
