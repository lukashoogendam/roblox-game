#!/bin/sh
# Capture the Roblox Studio main window (X11) and write a downscaled JPEG for review.
# Usage: tools/studio_shot.sh OUT.jpg [crop: x,y,w,h in window pixels]
set -e
OUT="$1"; CROP="$2"
WIN=$(xwininfo -root -tree | grep -E '"[^"]* - Roblox Studio"' | grep -oE '0x[0-9a-f]+' | head -1)
[ -n "$WIN" ] || { echo "Roblox Studio window not found" >&2; exit 1; }
TMP="$(mktemp --suffix=.png)"
import -silent -window "$WIN" "$TMP"
python3 -I - "$TMP" "$OUT" "$CROP" <<'PY'
import sys
from PIL import Image
im = Image.open(sys.argv[1]).convert("RGB")
if sys.argv[3]:
    x, y, w, h = map(int, sys.argv[3].split(","))
    im = im.crop((x, y, x + w, y + h))
im.thumbnail((1600, 1600))
im.save(sys.argv[2], quality=85)
print(sys.argv[2], im.size)
PY
rm -f "$TMP"
