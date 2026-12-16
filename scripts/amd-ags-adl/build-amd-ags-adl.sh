#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
OUT_DIR="/tmp/vulmet_amd_ags_adl_build"
BUILD_VERSION="v1.0.0"
INSTALL_LAYER=0
SUPPORT_DIR="$HOME/Library/Application Support/Vulmet"

usage() {
  cat <<'EOF'
Usage: build-amd-ags-adl.sh [options]

Cross-compile Vulmet's open-source LGPL-2.1 Wine-builtin amd_ags_x64.dll and
native atiadlxx.dll / atiadlxy.dll shims using llvm-mingw.

Options:
  --version <label>        Layer version label (default: v1.0.0)
  --out-dir <dir>          Output directory (default: /tmp/vulmet_amd_ags_adl_build)
  --install-layer          Install built DLLs into ~/Library/Application Support/Vulmet/Layers/AMDShim/<version>/x86_64-windows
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
    *) echo "[amd-ags-adl-build] Unknown option: $1" >&2; usage >&2; exit 2 ;;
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

CC="${MINGW_CC:-}"
if [[ -z "$CC" ]]; then
  if command -v x86_64-w64-mingw32-clang >/dev/null 2>&1; then
    CC="x86_64-w64-mingw32-clang"
  elif command -v x86_64-w64-mingw32-gcc >/dev/null 2>&1; then
    CC="x86_64-w64-mingw32-gcc"
  fi
fi

if [[ -z "$CC" ]] || ! command -v "$CC" >/dev/null 2>&1; then
  echo "[amd-ags-adl-build] Missing x86_64-w64-mingw32-clang/gcc. Install llvm-mingw or set MINGW_BIN_DIR." >&2
  exit 1
fi

WIN64_OUT="$OUT_DIR/x86_64-windows"
mkdir -p "$WIN64_OUT"

stamp_wine_builtin() {
  local dll_path="$1"
  python3 - "$dll_path" <<'PY'
import struct, sys
p = sys.argv[1]
b = bytearray(open(p, "rb").read())
if len(b) < 0x80 or b[0:2] != b"MZ":
    raise SystemExit(f"Invalid DOS header in {p}")
e_lfanew = struct.unpack_from("<I", b, 0x3C)[0]
if e_lfanew < 0x58 or e_lfanew + 4 > len(b) or b[e_lfanew:e_lfanew + 4] != b"PE\x00\x00":
    raise SystemExit(f"Invalid PE header / e_lfanew=0x{e_lfanew:x} in {p}")
b[0x40:0x51] = b"Wine builtin DLL\x00"
open(p, "wb").write(b)
PY
}

AGS_DLL="$WIN64_OUT/amd_ags_x64.dll"
echo "[amd-ags-adl-build] Compiling $AGS_DLL with $(command -v "$CC")..."
"$CC" -shared -O2 -Wall -Wextra \
  "$SCRIPT_DIR/amd_ags_x64.c" "$SCRIPT_DIR/amd_ags_x64.def" \
  -o "$AGS_DLL" \
  -Wl,--enable-stdcall-fixup -Wl,--strip-all \
  -ladvapi32 -luuid
stamp_wine_builtin "$AGS_DLL"

ADL_DLL="$WIN64_OUT/atiadlxx.dll"
echo "[amd-ags-adl-build] Compiling $ADL_DLL with $(command -v "$CC")..."
"$CC" -shared -O2 -Wall -Wextra \
  "$SCRIPT_DIR/atiadlxx.c" "$SCRIPT_DIR/atiadlxx.def" \
  -o "$ADL_DLL" \
  -Wl,--enable-stdcall-fixup -Wl,--strip-all \
  -ladvapi32 -luuid
stamp_wine_builtin "$ADL_DLL"
cp -p "$ADL_DLL" "$WIN64_OUT/atiadlxy.dll"

AGS_SHA="$(shasum -a 256 "$AGS_DLL" | awk '{print $1}')"
ADL_SHA="$(shasum -a 256 "$ADL_DLL" | awk '{print $1}')"
echo "[amd-ags-adl-build] Built amd_ags_x64.dll (sha256=${AGS_SHA}) and atiadlxx.dll (sha256=${ADL_SHA})"

if [[ "$INSTALL_LAYER" -eq 1 ]]; then
  LAYER_ROOT="$SUPPORT_DIR/Layers/AMDShim"
  TARGET_DIR="$LAYER_ROOT/$BUILD_VERSION"
  mkdir -p "$TARGET_DIR/x86_64-windows"
  cp -p "$AGS_DLL" "$ADL_DLL" "$WIN64_OUT/atiadlxy.dll" "$TARGET_DIR/x86_64-windows/"
  NOW_TS="$(date +%s)"
  python3 - "$LAYER_ROOT/current.json" "$BUILD_VERSION" "$TARGET_DIR" "$AGS_SHA" "$NOW_TS" <<'PY'
import json, sys
out_path, ver, tdir, sha, ts = sys.argv[1:6]
payload = {
    "kind": "amd-ags-adl-shim",
    "version": ver,
    "path": tdir,
    "sha256": sha,
    "source_url": f"local-build://vulmet/amd-ags-adl/{ver}",
    "installed_at": int(ts),
}
with open(out_path, "w", encoding="utf-8") as fh:
    json.dump(payload, fh, indent=2, sort_keys=True)
    fh.write("\n")
PY
  echo "[amd-ags-adl-build] Installed managed layer: $TARGET_DIR/x86_64-windows/"
fi
