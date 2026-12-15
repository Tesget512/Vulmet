#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
OUT_DIR="/tmp/vulmet_virtual_gamepad_build"
INSTALL_TOOLS=0
SUPPORT_DIR="$HOME/Library/Application Support/Vulmet"

usage() {
  cat <<'EOF'
Usage: build-virtual-gamepad.sh [options]

Cross-compile Vulmet's Wine-builtin-stamped virtual XInput gamepad DLLs
(xinput1_3.dll, xinput1_4.dll, xinput9_1_0.dll) using llvm-mingw.

Options:
  --out-dir <dir>          Output directory (default: /tmp/vulmet_virtual_gamepad_build)
  --install-tools          Install built DLLs into ~/Library/Application Support/Vulmet/Tools/virtual-gamepad
  --support-dir <dir>      Vulmet Application Support dir (default: ~/Library/Application Support/Vulmet)
  -h, --help               Show this help
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --out-dir) OUT_DIR="${2:-}"; shift 2 ;;
    --install-tools) INSTALL_TOOLS=1; shift ;;
    --support-dir) SUPPORT_DIR="${2:-}"; shift 2 ;;
    -h|--help) usage; exit 0 ;;
    *) echo "[virtual-gamepad-build] Unknown option: $1" >&2; usage >&2; exit 2 ;;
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
  echo "[virtual-gamepad-build] Missing x86_64-w64-mingw32-clang/gcc. Install llvm-mingw or set MINGW_BIN_DIR." >&2
  exit 1
fi

WIN64_OUT="$OUT_DIR/x86_64-windows"
mkdir -p "$WIN64_OUT"

build_one() {
  local dll_name="$1"
  local def_file="$2"
  local out_dll="$WIN64_OUT/$dll_name"

  echo "[virtual-gamepad-build] Compiling $out_dll with $(command -v "$CC")..."
  "$CC" -shared -O2 -Wall -Wextra \
    -fno-builtin -mno-stack-arg-probe -nostdlib \
    "$SCRIPT_DIR/virtual_xinput.c" "$def_file" \
    -o "$out_dll" \
    -Wl,-e,DllMain -Wl,--enable-stdcall-fixup -Wl,--strip-all \
    -lkernel32

  python3 - "$out_dll" <<'PY'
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

  if command -v llvm-readobj >/dev/null 2>&1; then
    local imports
    imports="$(llvm-readobj --coff-imports "$out_dll" | grep -E '^\s*Name:' | sed 's/^[[:space:]]*Name:[[:space:]]*//' || true)"
    echo "[virtual-gamepad-build] $dll_name imports:"
    printf '%s\n' "$imports" | sed 's/^/  /'
    local bad
    bad="$(printf '%s\n' "$imports" | grep -vi '^KERNEL32\.dll$' || true)"
    if [[ -n "$bad" ]]; then
      echo "[virtual-gamepad-build] Unexpected non-KERNEL32 import in $dll_name: $bad" >&2
      exit 1
    fi
    echo "[virtual-gamepad-build] $dll_name exports:"
    llvm-readobj --coff-exports "$out_dll" | grep -E 'Name:|Ordinal:' | sed 's/^/  /'
  fi
}

build_one "xinput1_3.dll" "$SCRIPT_DIR/xinput1_3.def"
build_one "xinput1_4.dll" "$SCRIPT_DIR/xinput1_4.def"
build_one "xinput9_1_0.dll" "$SCRIPT_DIR/xinput9_1_0.def"

if [[ "$INSTALL_TOOLS" -eq 1 ]]; then
  TOOL_DST="$SUPPORT_DIR/Tools/virtual-gamepad/x86_64-windows"
  mkdir -p "$TOOL_DST"
  cp -p "$WIN64_OUT/xinput1_3.dll" "$WIN64_OUT/xinput1_4.dll" "$WIN64_OUT/xinput9_1_0.dll" "$TOOL_DST/"
  echo "[virtual-gamepad-build] Installed tools to $TOOL_DST"
fi
