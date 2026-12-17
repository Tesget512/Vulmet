#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
OUT_DIR="/tmp/vulmet_macdrv_input_build"
BUILD_VERSION="v1.4.0"
INSTALL_LAYER=0
SUPPORT_DIR="$HOME/Library/Application Support/Vulmet"

usage() {
  cat <<'EOF'
Usage: build-macdrv-input-shim.sh [options]

Compile Vulmet's open-source LGPL-2.1 macOS winemac.drv pinned-cursor input shim
(libvulmet_macdrv_input.dylib) using Apple Command Line Tools clang.

Options:
  --version <label>        Layer version label (default: v1.4.0)
  --out-dir <dir>          Output directory (default: /tmp/vulmet_macdrv_input_build)
  --install-layer          Install built dylib into ~/Library/Application Support/Vulmet/Layers/MacDrvInputShim/<version>
  --support-dir <dir>      Vulmet Application Support dir (default: ~/Library/Application Support/Vulmet)
  -h, --help               Show this help
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --version) BUILD_VERSION="${2:-}"; shift 2 ;;
    --out-dir) OUT_DIR="${2:-}"; shift 2 ;;
    --install-layer) INSTALL_LAYER=1; shift ;;
    --support-dir) SUPPORT_DIR="${2:-}"; shift 2 ;;
    -h|--help) usage; exit 0 ;;
    *) echo "[macdrv-input-build] Unknown option: $1" >&2; usage >&2; exit 2 ;;
  esac
done

export DEVELOPER_DIR="/Library/Developer/CommandLineTools"
export PATH="/usr/bin:/bin:/usr/sbin:/sbin"

mkdir -p "$OUT_DIR"
OUT_DYLIB="$OUT_DIR/libvulmet_macdrv_input.dylib"

echo "[macdrv-input-build] Compiling $OUT_DYLIB (x86_64)..."
clang -arch x86_64 -mmacosx-version-min=14.0 -shared -O2 -Wall -Wextra -fobjc-arc \
  "$SCRIPT_DIR/vulmet_macdrv_input.m" \
  -framework AppKit -framework CoreGraphics -framework Foundation -framework QuartzCore \
  -install_name "@rpath/libvulmet_macdrv_input.dylib" \
  -o "$OUT_DYLIB"

DYLIB_SHA="$(shasum -a 256 "$OUT_DYLIB" | awk '{print $1}')"
echo "[macdrv-input-build] Built $OUT_DYLIB (sha256=${DYLIB_SHA})"

if [[ "$INSTALL_LAYER" -eq 1 ]]; then
  LAYER_ROOT="$SUPPORT_DIR/Layers/MacDrvInputShim"
  TARGET_DIR="$LAYER_ROOT/$BUILD_VERSION"
  mkdir -p "$TARGET_DIR"
  cp -p "$OUT_DYLIB" "$TARGET_DIR/libvulmet_macdrv_input.dylib"
  NOW_TS="$(date +%s)"
  python3 - "$LAYER_ROOT/current.json" "$BUILD_VERSION" "$TARGET_DIR" "$DYLIB_SHA" "$NOW_TS" <<'PY'
import json, sys
out_path, ver, tdir, sha, ts = sys.argv[1:6]
payload = {
    "kind": "macdrv-input-shim",
    "version": ver,
    "path": tdir,
    "sha256": sha,
    "source_url": f"local-build://vulmet/macdrv-input-shim/{ver}",
    "installed_at": int(ts),
}
with open(out_path, "w", encoding="utf-8") as fh:
    json.dump(payload, fh, indent=2, sort_keys=True)
    fh.write("\n")
PY
  echo "[macdrv-input-build] Installed managed layer: $TARGET_DIR/libvulmet_macdrv_input.dylib"
fi
