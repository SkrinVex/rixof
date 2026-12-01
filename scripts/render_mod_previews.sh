#!/usr/bin/env bash
# Renders crisp 1280x720 3D studio previews (3/4 front hero + 3/4 rear + configs)
# of one or more Rigs of Rods .zip mods on the real N-Labs 0.5 map via Godot 4.
#
# Usage:
#   ./scripts/render_mod_previews.sh /path/out_dir /path/mod1.zip [/path/mod2.zip ...]
set -euo pipefail

if [ "$#" -lt 2 ]; then
  echo "Usage: $0 <output_dir> <mod1.zip> [mod2.zip ...]" >&2
  exit 1
fi

OUT_DIR="$1"
shift
mkdir -p "$OUT_DIR"

JOINED=""
for f in "$@"; do
  ABS="$(realpath "$f")"
  if [ -z "$JOINED" ]; then
    JOINED="$ABS"
  else
    JOINED="${JOINED}:${ABS}"
  fi
done

PROJ_DIR="$(cd "$(dirname "$0")/../godot_project" && pwd)"
RENDER_ZIPS="$JOINED" \
RENDER_OUT_DIR="$(realpath "$OUT_DIR")" \
LIBGL_ALWAYS_SOFTWARE=1 \
xvfb-run -a -s "-screen 0 1280x720x24" \
  /usr/local/bin/godot4 --rendering-driver opengl3 \
  --path "$PROJ_DIR" \
  --script res://tests/render_nlabs_previews.gd
