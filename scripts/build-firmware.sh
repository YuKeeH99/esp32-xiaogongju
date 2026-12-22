#!/bin/bash
set -e
cd "$(dirname "$0")/../firmware"
if ! command -v idf.py >/dev/null; then
  source "${IDF_PATH:-$HOME/esp/idf-extract/esp-idf-v6.0.1}/export.sh"
fi
idf.py -DIDF_TARGET=esp32s3 build
