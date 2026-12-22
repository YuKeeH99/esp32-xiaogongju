#!/bin/bash
# Build a short, synthetic diagnostic clip locally. No microphone access.
set -euo pipefail
dest="$1"
tmp=$(mktemp -d)
trap 'rm -f "$tmp/test.wav"; rmdir "$tmp"' EXIT
/usr/bin/say -v Tingting -r 175 -o "$tmp/test.wav" --file-format=WAVE --data-format=LEI16@16000 "今天下午三点开会"
python3 - "$tmp/test.wav" "$dest" <<'PY'
import sys
import wave
from pathlib import Path
with wave.open(sys.argv[1], "rb") as f:
    assert (f.getnchannels(), f.getsampwidth(), f.getframerate()) == (1, 2, 16000)
    assert 8000 <= f.getnframes() <= 64000
    Path(sys.argv[2]).write_bytes(f.readframes(f.getnframes()))
PY
