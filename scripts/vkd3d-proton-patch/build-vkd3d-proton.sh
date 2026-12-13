#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PATCH_DIR="$SCRIPT_DIR/patches"
UPSTREAM_REPO="https://github.com/HansKristian-Work/vkd3d-proton.git"
UPSTREAM_REF="v3.2"
BUILD_VERSION="v3.2-vulmet.2"
SOURCE_DIR=""
OUT_DIR="/tmp/vulmet_vkd3d_fl/release"
BUILD_X86=1
INSTALL_LAYER=0
DEPLOY_PREFIX=""
SUPPORT_DIR="$HOME/Library/Application Support/Vulmet"
DRY_RUN=0

usage() {
  cat <<'EOF'
Usage: build-vkd3d-proton.sh [options]

Fetch (or reuse) upstream vkd3d-proton, apply Vulmet patches from
scripts/vkd3d-proton-patch/patches/, cross-compile Windows PE DLLs
(x64 and optionally x86), and package a Vulmet-compatible tar.zst archive.

Options:
  --ref <git-ref>          Upstream git tag/branch/commit (default: v3.2)
  --version <label>        Output version label (default: v3.2-vulmet.2)
  --source-dir <dir>       Existing vkd3d-proton checkout (default: clone into <out-dir>/src)
  --out-dir <dir>          Output directory for builds & archive (default: /tmp/vulmet_vkd3d_fl/release)
  --patch-dir <dir>        Patch directory (default: scripts/vkd3d-proton-patch/patches)
  --x64-only               Skip x86 (32-bit) DLL build
  --install-layer          Install built layer into Vulmet Layers/vkd3d-proton/<version> and update current.json
  --deploy-prefix <dir>    Also copy built DLLs into <dir>/drive_c/windows/{system32,syswow64}
  --support-dir <dir>      Vulmet Application Support directory (default: ~/Library/Application Support/Vulmet)
  --dry-run                Print resolved toolchain & actions without building or writing files
  -h, --help               Show this help

Environment overrides:
  MINGW_BIN_DIR            Directory containing x86_64-w64-mingw32-gcc / widl / windres
  MESON_BIN_DIR            Directory containing meson
  GLSLANG_BIN_DIR          Directory containing glslang or glslangValidator
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --ref)
      UPSTREAM_REF="${2:-}"
      shift 2
      ;;
    --version)
      BUILD_VERSION="${2:-}"
      shift 2
      ;;
    --source-dir)
      SOURCE_DIR="${2:-}"
      shift 2
      ;;
    --out-dir)
      OUT_DIR="${2:-}"
      shift 2
      ;;
    --patch-dir)
      PATCH_DIR="${2:-}"
      shift 2
      ;;
    --x64-only)
      BUILD_X86=0
      shift
      ;;
    --install-layer)
      INSTALL_LAYER=1
      shift
      ;;
    --deploy-prefix)
      DEPLOY_PREFIX="${2:-}"
      shift 2
      ;;
    --support-dir)
      SUPPORT_DIR="${2:-}"
      shift 2
      ;;
    --dry-run)
      DRY_RUN=1
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "[vkd3d-build] Unknown option: $1" >&2
      usage >&2
      exit 2
      ;;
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

# Auto-discover cross-compilation tools without requiring global system mutation.
prepend_path_if_dir "/usr/local/bin"
prepend_path_if_dir "/opt/homebrew/bin"
prepend_path_if_dir "${GLSLANG_BIN_DIR:-}"
prepend_path_if_dir "${MESON_BIN_DIR:-}"
prepend_path_if_dir "${MINGW_BIN_DIR:-}"

for candidate in \
  "$HOME/Documents/AccelVK/build/tools/glslang/bin" \
  "$HOME/Documents/GPTK_For_x86/toolchains/venv/bin" \
  "$HOME/Documents/AccelVK/build/venv/bin" \
  "$HOME/Documents/GPTK_For_x86/toolchains"/llvm-mingw-*/bin; do
  prepend_path_if_dir "$candidate"
done
export PATH

require_tool() {
  local name="$1"
  if ! command -v "$name" >/dev/null 2>&1; then
    echo "[vkd3d-build] Missing required tool: $name" >&2
    return 1
  fi
}

MISSING=0
require_tool x86_64-w64-mingw32-gcc || MISSING=1
require_tool x86_64-w64-mingw32-g++ || MISSING=1
require_tool x86_64-w64-mingw32-windres || MISSING=1
if ! command -v widl >/dev/null 2>&1 && ! command -v x86_64-w64-mingw32-widl >/dev/null 2>&1; then
  echo "[vkd3d-build] Missing required tool: widl or x86_64-w64-mingw32-widl" >&2
  MISSING=1
fi
if [[ "$BUILD_X86" -eq 1 ]]; then
  require_tool i686-w64-mingw32-gcc || MISSING=1
  require_tool i686-w64-mingw32-g++ || MISSING=1
fi
require_tool meson || MISSING=1
require_tool ninja || MISSING=1
if ! command -v glslang >/dev/null 2>&1 && ! command -v glslangValidator >/dev/null 2>&1; then
  echo "[vkd3d-build] Missing required tool: glslang or glslangValidator" >&2
  MISSING=1
fi
require_tool zstd || MISSING=1

if [[ "$MISSING" -ne 0 ]]; then
  echo "[vkd3d-build] Toolchain incomplete. Set MINGW_BIN_DIR / MESON_BIN_DIR / GLSLANG_BIN_DIR or install via Homebrew/llvm-mingw." >&2
  exit 1
fi

PATCH_FILES=()
while IFS= read -r line; do
  [[ -n "$line" ]] && PATCH_FILES+=("$line")
done < <(find "$PATCH_DIR" -maxdepth 1 -type f \( -name '*.patch' -o -name '*.diff' \) | LC_ALL=C sort)

echo "[vkd3d-build] ref=$UPSTREAM_REF version=$BUILD_VERSION x86=$BUILD_X86 patches=${#PATCH_FILES[@]}"
echo "[vkd3d-build] x64-cc=$(command -v x86_64-w64-mingw32-gcc)"
echo "[vkd3d-build] meson=$(command -v meson) ninja=$(command -v ninja)"
echo "[vkd3d-build] glslang=$(command -v glslang || command -v glslangValidator)"

if [[ "$DRY_RUN" -eq 1 ]]; then
  echo "[vkd3d-build] dry-run complete."
  exit 0
fi

# Auto-use local proxy 127.0.0.1:7890 only when fetching from GitHub if no proxy is set.
if [[ -z "${http_proxy:-}" && -z "${https_proxy:-}" ]] && command -v nc >/dev/null 2>&1; then
  if nc -z -w 1 127.0.0.1 7890 >/dev/null 2>&1; then
    export http_proxy="http://127.0.0.1:7890"
    export https_proxy="http://127.0.0.1:7890"
  fi
fi

mkdir -p "$OUT_DIR"
OUT_ABS="$(cd "$OUT_DIR" && pwd)"

if [[ -z "$SOURCE_DIR" ]]; then
  SOURCE_DIR="$OUT_ABS/vkd3d-proton-src"
  if [[ ! -d "$SOURCE_DIR/.git" ]]; then
    echo "[vkd3d-build] Cloning $UPSTREAM_REPO ($UPSTREAM_REF)..."
    git clone --depth 1 --branch "$UPSTREAM_REF" --recursive "$UPSTREAM_REPO" "$SOURCE_DIR"
  fi
fi
SOURCE_ABS="$(cd "$SOURCE_DIR" && pwd)"

for patch_file in "${PATCH_FILES[@]}"; do
  name="$(basename "$patch_file")"
  if git -C "$SOURCE_ABS" apply --reverse --check "$patch_file" >/dev/null 2>&1; then
    echo "[vkd3d-build] Patch already applied: $name"
  else
    echo "[vkd3d-build] Applying patch: $name"
    git -C "$SOURCE_ABS" apply --check "$patch_file"
    git -C "$SOURCE_ABS" apply "$patch_file"
  fi
done

STAGE_DIR="$OUT_ABS/vkd3d-proton-$BUILD_VERSION"
BUILD_WORK="$OUT_ABS/build-work-$BUILD_VERSION"
mkdir -p "$STAGE_DIR" "$BUILD_WORK"

build_arch() {
  local arch="$1"
  local cross_file="$2"
  local bdir="$BUILD_WORK/build.$arch"
  echo "[vkd3d-build] Building $arch ($cross_file)..."
  if [[ -d "$bdir" ]]; then
    meson setup --wipe --cross-file "$SOURCE_ABS/$cross_file" \
      --buildtype release -Db_ndebug=true --strip \
      --prefix "$STAGE_DIR" --bindir "$arch" --libdir "$arch" \
      "$bdir" "$SOURCE_ABS"
  else
    meson setup --cross-file "$SOURCE_ABS/$cross_file" \
      --buildtype release -Db_ndebug=true --strip \
      --prefix "$STAGE_DIR" --bindir "$arch" --libdir "$arch" \
      "$bdir" "$SOURCE_ABS"
  fi
  ninja -C "$bdir" install
  find "$STAGE_DIR/$arch" -maxdepth 1 -type f ! -name '*.dll' -delete
}

build_arch x64 build-win64.txt
if [[ "$BUILD_X86" -eq 1 ]]; then
  build_arch x86 build-win32.txt
fi

cp -p "$SOURCE_ABS/setup_vkd3d_proton.sh" "$STAGE_DIR/setup_vkd3d_proton.sh"
chmod 755 "$STAGE_DIR/setup_vkd3d_proton.sh"

ARCHIVE_NAME="vkd3d-proton-$BUILD_VERSION.tar.zst"
ARCHIVE_PATH="$OUT_ABS/$ARCHIVE_NAME"
echo "[vkd3d-build] Packaging $ARCHIVE_PATH..."
tar -C "$OUT_ABS" -cf - "vkd3d-proton-$BUILD_VERSION" | zstd -q -19 -f -o "$ARCHIVE_PATH"
(cd "$OUT_ABS" && shasum -a 256 "$ARCHIVE_NAME" > "${ARCHIVE_NAME}.sha256")
ARCHIVE_SHA="$(awk '{print $1}' "${ARCHIVE_PATH}.sha256")"
echo "[vkd3d-build] Archive ready: $ARCHIVE_PATH (sha256=$ARCHIVE_SHA)"

if [[ "$INSTALL_LAYER" -eq 1 ]]; then
  LAYER_ROOT="$SUPPORT_DIR/Layers/vkd3d-proton"
  TARGET_DIR="$LAYER_ROOT/$BUILD_VERSION"
  mkdir -p "$TARGET_DIR/x64"
  cp -p "$STAGE_DIR/x64/d3d12.dll" "$TARGET_DIR/x64/d3d12.dll"
  cp -p "$STAGE_DIR/x64/d3d12core.dll" "$TARGET_DIR/x64/d3d12core.dll"
  if [[ "$BUILD_X86" -eq 1 ]]; then
    mkdir -p "$TARGET_DIR/x86"
    cp -p "$STAGE_DIR/x86/d3d12.dll" "$TARGET_DIR/x86/d3d12.dll"
    cp -p "$STAGE_DIR/x86/d3d12core.dll" "$TARGET_DIR/x86/d3d12core.dll"
  fi
  cp -p "$STAGE_DIR/setup_vkd3d_proton.sh" "$TARGET_DIR/setup_vkd3d_proton.sh"
  chmod 755 "$TARGET_DIR/setup_vkd3d_proton.sh"
  NOW_TS="$(date +%s)"
  python3 - "$LAYER_ROOT/current.json" "$BUILD_VERSION" "$TARGET_DIR" "$ARCHIVE_SHA" "$NOW_TS" <<'PY'
import json, sys
out_path, version, target_dir, sha256, now_ts = sys.argv[1:6]
payload = {
    "kind": "vkd3d-proton",
    "version": version,
    "path": target_dir,
    "sha256": sha256,
    "source_url": f"local-patch://vulmet/vkd3d-proton/{version}",
    "installed_at": int(now_ts),
}
with open(out_path, "w", encoding="utf-8") as fh:
    json.dump(payload, fh, indent=2, sort_keys=True)
    fh.write("\n")
PY
  echo "[vkd3d-build] Installed managed layer: $TARGET_DIR"
fi

if [[ -n "$DEPLOY_PREFIX" ]]; then
  SYS32="$DEPLOY_PREFIX/drive_c/windows/system32"
  SYSWOW64="$DEPLOY_PREFIX/drive_c/windows/syswow64"
  mkdir -p "$SYS32"
  cp -p "$STAGE_DIR/x64/d3d12.dll" "$SYS32/d3d12.dll"
  cp -p "$STAGE_DIR/x64/d3d12core.dll" "$SYS32/d3d12core.dll"
  if [[ "$BUILD_X86" -eq 1 && -d "$SYSWOW64" ]]; then
    cp -p "$STAGE_DIR/x86/d3d12.dll" "$SYSWOW64/d3d12.dll"
    cp -p "$STAGE_DIR/x86/d3d12core.dll" "$SYSWOW64/d3d12core.dll"
  fi
  MARKER="$DEPLOY_PREFIX/.vulmet-accelvk.json"
  if [[ -f "$MARKER" ]]; then
    python3 - "$MARKER" "$BUILD_VERSION" "$(date +%s)" <<'PY'
import json, sys
marker_path, vkd3d_ver, now_ts = sys.argv[1:4]
with open(marker_path, "r", encoding="utf-8") as fh:
    data = json.load(fh)
data["vkd3d_version"] = vkd3d_ver
data["deployed_at"] = int(now_ts)
with open(marker_path, "w", encoding="utf-8") as fh:
    json.dump(data, fh, indent=2, sort_keys=True)
    fh.write("\n")
PY
  fi
  echo "[vkd3d-build] Deployed DLLs to prefix: $DEPLOY_PREFIX"
fi
