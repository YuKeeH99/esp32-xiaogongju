#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
if ! command -v cargo >/dev/null; then source "$HOME/.cargo/env"; fi
export MACOSX_DEPLOYMENT_TARGET=14.0
cargo build --locked --release
mkdir -p dist .localwork/ShengJian.iconset
staging=$(mktemp -d "$PWD/dist/build-XXXXXXXX")
app="$staging/声笺.app"
c="$app/Contents"
mkdir -p "$c"/{MacOS,Resources}
cp macos/Info.plist "$c/Info.plist"
scripts/sample.sh "$c/Resources/SpeechCheck.pcm"
swift scripts/icon.swift .localwork/ShengJian.iconset
iconutil -c icns .localwork/ShengJian.iconset -o "$c/Resources/ShengJian.icns"
if [[ -f THIRD_PARTY.md ]]; then cp THIRD_PARTY.md "$c/Resources/"; fi
swiftc -O -target arm64-apple-macos14.0 -warnings-as-errors -import-objc-header macos/Bridge.h macos/*.swift \
  -Ltarget/release -lshengjian -framework IOKit -framework Security -framework CoreFoundation -liconv \
  -o "$c/MacOS/ShengJian"
codesign --force --sign - "$app"
codesign --verify --strict --deep "$app"
if [[ -d dist/声笺.app ]]; then mv dist/声笺.app "$staging/previous.app"; fi
mv "$app" dist/
if [[ -d "$staging/previous.app" ]]; then rm -rf "$staging/previous.app"; fi
rmdir "$staging"
echo "Built $PWD/dist/声笺.app"
