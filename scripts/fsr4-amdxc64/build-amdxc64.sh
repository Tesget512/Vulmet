#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
OUT_DIR="/tmp/vulmet_amdxc64_build"
BUILD_VERSION="v1.0.0"
INSTALL_LAYER=0
SUPPORT_DIR="$HOME/Library/Application Support/Vulmet"

usage() {
  cat <<'EOF'
Usage: build-amdxc64.sh [options]

Cross-compile Vulmet's open-source LGPL-2.1 amdxc64.dll FSR 4 shim using llvm-mingw.

Options:
  --version <label>        Layer version label (default: v1.0.0)
  --out-dir <dir>          Output directory (default: /tmp/vulmet_amdxc64_build)
  --install-layer          Install built amdxc64.dll into Vulmet Layers/FSR4Shim/<version>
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
    *) echo "[amdxc64-build] Unknown option: $1" >&2; usage >&2; exit 2 ;;
  esac
done

prepend_path_if_dir() {
  local dir="${1:-}"
  if [[ -n "$dir" && -d "$dir" ]]; then
    case ":$PATH:" in
      *":$dir:"*) ;;
      *) PATH="$dir:$PATH" ;;
    esac
  fi
}

prepend_path_if_dir "/usr/local/bin"
prepend_path_if_dir "/opt/homebrew/bin"
prepend_path_if_dir "${MINGW_BIN_DIR:-}"
for candidate in "$HOME/Documents/GPTK_For_x86/toolchains"/llvm-mingw-*/bin; do
  prepend_path_if_dir "$candidate"
done
export PATH

CC="${MINGW_CC:-x86_64-w64-mingw32-gcc}"
if ! command -v "$CC" >/dev/null 2>&1; then
  echo "[amdxc64-build] Missing $CC. Install llvm-mingw or set MINGW_BIN_DIR." >&2
  exit 1
fi

mkdir -p "$OUT_DIR"
OUT_DLL="$OUT_DIR/amdxc64.dll"

echo "[amdxc64-build] Compiling $OUT_DLL with $(command -v "$CC")..."
"$CC" -shared -O2 -Wall -Wextra -Wno-unused-function \
  "$SCRIPT_DIR/amdxc64.c" "$SCRIPT_DIR/amdxc64.def" \
  -o "$OUT_DLL" \
  -Wl,--enable-stdcall-fixup -Wl,--strip-all \
  -ldxgi -luuid

DLL_SHA="$(shasum -a 256 "$OUT_DLL" | awk '{print $1}')"
DLL_SIZE="$(stat -f %z "$OUT_DLL")"
echo "[amdxc64-build] Built $OUT_DLL (${DLL_SIZE} B, sha256=${DLL_SHA})"

if command -v llvm-readobj >/dev/null 2>&1; then
  echo "[amdxc64-build] Verifying PE64 exports..."
  llvm-readobj --coff-exports "$OUT_DLL" | grep -E 'Name:' | sed 's/^/  /'
fi

if [[ "$INSTALL_LAYER" -eq 1 ]]; then
  LAYER_ROOT="$SUPPORT_DIR/Layers/FSR4Shim"
  TARGET_DIR="$LAYER_ROOT/$BUILD_VERSION"
  mkdir -p "$TARGET_DIR/x64"
  cp -p "$OUT_DLL" "$TARGET_DIR/x64/amdxc64.dll"
  NOW_TS="$(date +%s)"
  python3 - "$LAYER_ROOT/current.json" "$BUILD_VERSION" "$TARGET_DIR" "$DLL_SHA" "$NOW_TS" <<'PY'
import json, sys
out_path, ver, tdir, sha, ts = sys.argv[1:6]
payload = {
    "kind": "fsr4-shim",
    "version": ver,
    "path": tdir,
    "sha256": sha,
    "source_url": f"local-build://vulmet/fsr4-amdxc64/{ver}",
    "installed_at": int(ts),
}
with open(out_path, "w", encoding="utf-8") as fh:
    json.dump(payload, fh, indent=2, sort_keys=True)
    fh.write("\n")
PY
  echo "[amdxc64-build] Installed managed layer: $TARGET_DIR/x64/amdxc64.dll"
fi
