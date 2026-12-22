#!/bin/bash
# The debug fixture accepts only its test marker and sends Ark requests to loopback.
set -euo pipefail
cd "$(dirname "$0")/.."
umask 077
mkdir -p .localwork
if ! command -v cargo >/dev/null; then source "$HOME/.cargo/env"; fi
if [[ " $* " == *" --hardware "* ]]; then
  if pgrep -x ShengJian >/dev/null; then echo '请退出声笺后再运行开发板测试。' >&2; exit 1; fi
  python3 tests/sample.py
fi
scripts/sample.sh .localwork/check.pcm
cargo build --locked --features fixture
swiftc -target arm64-apple-macos14.0 -warnings-as-errors -import-objc-header macos/Bridge.h macos/{CursorInput,State,Views}.swift tests/Smoke.swift \
  -Ltarget/debug -lshengjian -framework IOKit -framework Security -framework CoreFoundation -liconv -o .localwork/smoke
python3 tests/fixture.py "$@"
