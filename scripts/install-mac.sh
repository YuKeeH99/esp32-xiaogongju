#!/bin/bash
# Per-user install, without login items, background services or elevated permissions.
set -euo pipefail
cd "$(dirname "$0")/.."
app=dist/声笺.app
dest="$HOME/Applications/声笺.app"
if [[ ! -d "$app" ]]; then echo '先运行 scripts/build-mac.sh' >&2; exit 1; fi
codesign --verify --strict --deep "$app"
mkdir -p "$HOME/Applications"
if [[ -e "$dest" ]]; then
  test "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$dest/Contents/Info.plist")" = com.yukee.shengjian
  if pgrep -x ShengJian >/dev/null; then echo '请先退出正在运行的声笺。' >&2; exit 1; fi
  backup=$(mktemp -d "$HOME/Applications/.shengjian-backup-XXXXXXXX")
  mv "$dest" "$backup/声笺.app"
  echo "上一版保存在 $backup"
fi
ditto "$app" "$dest"
codesign --verify --strict --deep "$dest"
open "$dest"
