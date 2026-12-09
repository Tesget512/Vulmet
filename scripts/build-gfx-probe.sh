#!/bin/sh
# Cross-compiles tools/gfx-probe/port86_gfx_probe.c into a standalone Win64 binary
# at Resources/tools/port86-gfx-probe.exe using llvm-mingw.
set -eu

REPO_ROOT=$(cd "$(dirname "$0")/.." && pwd)
SRC="$REPO_ROOT/tools/gfx-probe/port86_gfx_probe.c"
OUT="${1:-$REPO_ROOT/Resources/tools/port86-gfx-probe.exe}"

find_compiler() {
  if [ -n "${LLVM_MINGW_CC:-}" ] && [ -x "$LLVM_MINGW_CC" ]; then
    printf "%s" "$LLVM_MINGW_CC"
    return 0
  fi
  if [ -n "${LLVM_MINGW_DIR:-}" ] && [ -x "$LLVM_MINGW_DIR/bin/x86_64-w64-mingw32-clang" ]; then
    printf "%s" "$LLVM_MINGW_DIR/bin/x86_64-w64-mingw32-clang"
    return 0
  fi
  if command -v x86_64-w64-mingw32-clang >/dev/null 2>&1; then
    command -v x86_64-w64-mingw32-clang
    return 0
  fi
  if command -v x86_64-w64-mingw32-gcc >/dev/null 2>&1; then
    command -v x86_64-w64-mingw32-gcc
    return 0
  fi
  for candidate in \
    "$HOME/Documents/GPTK_For_x86/toolchains"/llvm-mingw*/bin/x86_64-w64-mingw32-clang \
    /opt/llvm-mingw*/bin/x86_64-w64-mingw32-clang \
    /usr/local/opt/llvm-mingw*/bin/x86_64-w64-mingw32-clang
  do
    if [ -x "$candidate" ]; then
      printf "%s" "$candidate"
      return 0
    fi
  done
  return 1
}

CC=$(find_compiler) || {
  echo "build-gfx-probe: x86_64-w64-mingw32-clang not found (set LLVM_MINGW_DIR or LLVM_MINGW_CC)" >&2
  exit 1
}

mkdir -p "$(dirname "$OUT")"
"$CC" -std=c11 -O2 -Wall -Wextra -Wno-unused-parameter \
  -DUNICODE -D_UNICODE \
  -s -static-libgcc \
  "$SRC" -o "$OUT" \
  -luser32 -lgdi32 -lversion -lwinmm -lole32 -luuid

chmod 755 "$OUT"
echo "Built: $OUT ($(wc -c < "$OUT" | tr -d ' ') bytes) via $CC"
