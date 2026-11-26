#!/bin/zsh
# Creates throwaway drill photos for trying "Move Rejects to Trash" by hand.
# Never point the app's trash action at a real photo library while testing.
# Usage: zsh scripts/make-drill-photos.sh [folder]   (default: ./drill/Drill-<timestamp>)
set -euo pipefail
cd "$(dirname "$0")/.."
target="${1:-drill/Drill-$(date +%Y%m%d-%H%M%S)}"
if [[ -e "$target" ]]; then
  echo "[drill] $target already exists; choose another folder" >&2
  exit 1
fi
mkdir -p "$target"
/usr/bin/python3 - "$target" <<'PY'
import struct, sys, zlib, pathlib
folder = pathlib.Path(sys.argv[1])
def png(path, rgb):
    w = h = 64
    raw = b"".join(b"\x00" + bytes(rgb) * w for _ in range(h))
    def chunk(kind, data):
        return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data) & 0xFFFFFFFF)
    path.write_bytes(b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", w, h, 8, 2, 0, 0, 0))
                     + chunk(b"IDAT", zlib.compress(raw)) + chunk(b"IEND", b""))
colors = [(200, 60, 60), (60, 160, 60), (60, 60, 200), (200, 200, 60), (120, 120, 120)]
for index, color in enumerate(colors, 1):
    png(folder / f"DRILL_{index:04d}.png", color)
for index in (1, 3):  # two photos with a same-name XMP sidecar
    (folder / f"DRILL_{index:04d}.xmp").write_text('<x:xmpmeta xmlns:x="adobe:ns:meta/"/>\n')
PY
echo "[drill] created $(ls "$target" | wc -l | tr -d ' ') files in $target"
