#!/bin/sh
# Standalone Vulmet bundler (zero dependency on GPTK_For_x86 parent repo).
# Supports both:
#   1) Vulmet.app with built-in MangoHud (discovers graphics runtimes at launch)
#   2) All-in-one Vulmet.app via --d3dmetal-dir <extracted-D3DMetal-x86-dir>
set -eu

REPO_ROOT=$(cd "$(dirname "$0")/.." && pwd)
DIST_ROOT="$REPO_ROOT/dist"
D3DMETAL_DIR="${D3DMETAL_DIR:-}"
# Legacy compatibility: read-only fallback to PORT86_* env vars when VULMET_* is unset.
RUNTIME_DIR="${VULMET_RUNTIME_DIR:-${PORT86_RUNTIME_DIR:-}}"
CLI_DIR="${VULMET_CLI_DIR:-${PORT86_CLI_DIR:-}}"
MANGOHUD_LAYER_DIR="${MANGOHUD_LAYER_DIR:-$REPO_ROOT/../MangoHud-macOS/dist/MangoHud-macos-layer/explicit_layer.d}"
MANGOHUD_LICENSE="${MANGOHUD_LICENSE:-$REPO_ROOT/../MangoHud-macOS/LICENSE}"
CANDIDATE=""
INSTALL_APP=0
INSTALL_DIR="/Applications"

usage() {
  cat >&2 <<'EOF'
Usage: scripts/build-app.sh [options]
Options:
  --d3dmetal-dir <dir>   Extracted D3DMetal-x86 release directory (contains bin/, lib/, share/)
  --runtime-dir <dir>    Explicit runtime dir containing x86_64-windows/ & x86_64-unix/
  --cli-dir <dir>        Explicit CLI dir containing gptk-x86, gameportingtoolkit-x86, gptk-x86-doctor
  --out-dir <dir>        Output directory (default: ./dist)
  --candidate <label>    Optional lowercase candidate label
  --install              Atomically install signed .app to /Applications (or --install-dir) and refresh Launch Services
  --install-dir <dir>    Target directory for --install (default: /Applications)
  -h, --help             Show this help
Environment:
  MANGOHUD_LAYER_DIR     MangoHud-macOS layer package or its explicit_layer.d directory
  MANGOHUD_LICENSE       Corresponding MIT notice (default: ../MangoHud-macOS/LICENSE)
EOF
  exit 2
}

while [ $# -gt 0 ]; do
  case "$1" in
    --d3dmetal-dir)
      [ $# -ge 2 ] || usage
      D3DMETAL_DIR="$2"
      shift 2
      ;;
    --runtime-dir)
      [ $# -ge 2 ] || usage
      RUNTIME_DIR="$2"
      shift 2
      ;;
    --cli-dir)
      [ $# -ge 2 ] || usage
      CLI_DIR="$2"
      shift 2
      ;;
    --out-dir)
      [ $# -ge 2 ] || usage
      DIST_ROOT="$2"
      shift 2
      ;;
    --candidate)
      [ $# -ge 2 ] || usage
      case "$2" in
        ''|[!a-z0-9]*|*[!a-z0-9-]*)
          echo "build-app: invalid candidate label '$2'" >&2
          exit 2
          ;;
      esac
      CANDIDATE="$2"
      shift 2
      ;;
    --install)
      INSTALL_APP=1
      shift
      ;;
    --install-dir)
      [ $# -ge 2 ] || usage
      INSTALL_DIR="$2"
      shift 2
      ;;
    --keep-dist-app)
      echo "build-app: warning: --keep-dist-app is ignored to prevent duplicate Spotlight/Launch Services .app entries" >&2
      shift
      ;;
    -h|--help)
      usage
      ;;
    *)
      echo "build-app: unknown argument: $1" >&2
      usage
      ;;
  esac
done

if [ -n "$D3DMETAL_DIR" ]; then
  D3DMETAL_ABS=$(cd "$D3DMETAL_DIR" && pwd)
  [ -z "$CLI_DIR" ] && CLI_DIR="$D3DMETAL_ABS/bin"
  if [ -z "$RUNTIME_DIR" ]; then
    if [ -d "$D3DMETAL_ABS/lib/x86_64-windows" ] && [ -f "$D3DMETAL_ABS/lib/x86_64-unix/winemetal.so" ]; then
      RUNTIME_DIR="$D3DMETAL_ABS/lib"
    elif [ -d "$D3DMETAL_ABS/x86_64-windows" ] && [ -f "$D3DMETAL_ABS/x86_64-unix/winemetal.so" ]; then
      RUNTIME_DIR="$D3DMETAL_ABS"
    fi
  fi
fi

# Never allow MinGW/Wine toolchains on PATH when building native macOS binaries.
SYS_PATH="/usr/bin:/bin:/usr/sbin:/sbin"
# MangoHud is a required release input, never a binary in the Vulmet checkout.
# Reject bare library names: the loader must resolve the dylib beside the manifest.
if [ -d "$MANGOHUD_LAYER_DIR/explicit_layer.d" ]; then
  MANGOHUD_LAYER_DIR="$MANGOHUD_LAYER_DIR/explicit_layer.d"
fi
MANGOHUD_MANIFEST="$MANGOHUD_LAYER_DIR/MangoHud.x86_64.json"
MANGOHUD_LIBRARY="$MANGOHUD_LAYER_DIR/libMangoHud.dylib"
for input in "$MANGOHUD_MANIFEST" "$MANGOHUD_LIBRARY" "$MANGOHUD_LICENSE"; do
  if [ ! -f "$input" ] || [ ! -s "$input" ] || [ -L "$input" ]; then
    echo "build-app: missing or invalid MangoHud input: $input (set MANGOHUD_LAYER_DIR and MANGOHUD_LICENSE)" >&2
    exit 1
  fi
done
if [ "$(/usr/bin/plutil -extract layer.name raw -o - "$MANGOHUD_MANIFEST")" != "VK_LAYER_MANGOHUD_overlay_x86_64" ] ||
   [ "$(/usr/bin/plutil -extract layer.library_path raw -o - "$MANGOHUD_MANIFEST")" != "./libMangoHud.dylib" ]; then
  echo "build-app: invalid layer name or non-portable library_path in $MANGOHUD_MANIFEST" >&2
  exit 1
fi
PATH="$SYS_PATH" lipo "$MANGOHUD_LIBRARY" -verify_arch x86_64
SHORT_SHA=$(git -C "$REPO_ROOT" rev-parse --short HEAD 2>/dev/null || echo "unknown")
COMMIT_COUNT=$(git -C "$REPO_ROOT" rev-list --count HEAD 2>/dev/null || echo "1")
if [ -n "${RELEASE_VERSION:-}" ]; then
  VER="$RELEASE_VERSION"
else
  if DESCR=$(git -C "$REPO_ROOT" describe --tags --match 'v*' --dirty 2>/dev/null); then
    case "$DESCR" in
      *-*) VER="v0.5.2-preview-${SHORT_SHA}" ;;
      *) VER="$DESCR" ;;
    esac
  else
    VER="v0.5.2-preview-${SHORT_SHA}"
  fi
fi
VER_SAFE=$(printf "%s" "$VER" | tr '/' '_')
SHORT_VER=$(printf "%s" "$VER" | sed 's/^v//' | cut -d'-' -f1)
case "$SHORT_VER" in
  ''|*[!0-9.]*) SHORT_VER="0.5.2" ;;
esac
case "$COMMIT_COUNT" in
  ''|*[!0-9]*) COMMIT_COUNT="1" ;;
esac
BUNDLE_VERSION="${SHORT_VER}.${COMMIT_COUNT}"

APP_NAME="Vulmet"
APP_DISPLAY_NAME="$APP_NAME"
BUNDLE_ID="org.vulmet.app"
if [ -n "$CANDIDATE" ]; then
  APP_DISPLAY_NAME="$APP_NAME ($CANDIDATE)"
  BUNDLE_ID="$BUNDLE_ID.candidate.$CANDIDATE"
  VER_SAFE="$VER_SAFE-$CANDIDATE"
fi
ZIP_NAME="Vulmet-${VER_SAFE}-macos-x86_64.zip"
ZIP_PATH="$DIST_ROOT/$ZIP_NAME"

STAGE_DIR=$(mktemp -d "${TMPDIR:-/tmp}/vulmet-stage.XXXXXX")
INSTALL_STAGE=""
cleanup_staging() {
  rm -rf "$STAGE_DIR"
  if [ -n "$INSTALL_STAGE" ] && [ -d "$INSTALL_STAGE" ]; then
    rm -rf "$INSTALL_STAGE"
  fi
}
trap cleanup_staging EXIT
APP_BUNDLE="$STAGE_DIR/${APP_DISPLAY_NAME}.app"
TMP_ICON="$STAGE_DIR/icon"
mkdir -p "$TMP_ICON"

BUNDLED_WINETRICKS="$REPO_ROOT/Resources/tools/winetricks"
if [ ! -f "$BUNDLED_WINETRICKS" ]; then
  echo "build-app: missing bundled winetricks script $BUNDLED_WINETRICKS" >&2
  exit 1
fi
BUNDLED_GFX_PROBE="$REPO_ROOT/Resources/tools/vulmet-probe.exe"
if [ ! -f "$BUNDLED_GFX_PROBE" ] && [ -x "$REPO_ROOT/scripts/build-gfx-probe.sh" ]; then
  "$REPO_ROOT/scripts/build-gfx-probe.sh" "$BUNDLED_GFX_PROBE" || true
fi
BUNDLED_VKD3D_ARCHIVE="$REPO_ROOT/Resources/layers/vkd3d-proton-v3.2-vulmet.2.tar.zst"
if [ ! -f "$BUNDLED_VKD3D_ARCHIVE" ] && [ -x "$REPO_ROOT/scripts/vkd3d-proton-patch/build-vkd3d-proton.sh" ]; then
  mkdir -p "$REPO_ROOT/Resources/layers"
  "$REPO_ROOT/scripts/vkd3d-proton-patch/build-vkd3d-proton.sh" --out-dir "$REPO_ROOT/Resources/layers" || true
fi
case "$(head -n 1 "$BUNDLED_WINETRICKS")" in
  '#!'*) ;;
  *)
    echo "build-app: invalid bundled winetricks script (missing #! shebang): $BUNDLED_WINETRICKS" >&2
    exit 1
    ;;
esac
if ! head -c 4096 "$BUNDLED_WINETRICKS" | grep -qi "winetricks"; then
  echo "build-app: invalid bundled winetricks script (missing winetricks header): $BUNDLED_WINETRICKS" >&2
  exit 1
fi

mkdir -p "$DIST_ROOT"

echo "[1/5] Building Vulmet SwiftUI & CLI release binaries (x86_64)..."
(
  cd "$REPO_ROOT"
  PATH="$SYS_PATH" xcrun -sdk macosx swift build -c release --arch x86_64
)
BIN_DIR=$(cd "$REPO_ROOT" && PATH="$SYS_PATH" xcrun -sdk macosx swift build -c release --arch x86_64 --show-bin-path)
SWIFT_BIN="$BIN_DIR/Vulmet"
CLI_BIN="$BIN_DIR/vulmet-cli"
[ -x "$SWIFT_BIN" ] || { echo "build-app: missing built executable $SWIFT_BIN" >&2; exit 1; }
[ -x "$CLI_BIN" ] || { echo "build-app: missing built CLI executable $CLI_BIN" >&2; exit 1; }

echo "[2/5] Generating AppIcon.icns..."
PATH="$SYS_PATH" xcrun -sdk macosx swift "$REPO_ROOT/scripts/make-app-icon.swift" "$TMP_ICON/AppIcon.icns"

echo "[3/5] Assembling ${APP_BUNDLE}..."
rm -rf "$APP_BUNDLE"
mkdir -p "$APP_BUNDLE/Contents/MacOS" "$APP_BUNDLE/Contents/Resources/share" "$APP_BUNDLE/Contents/Resources/tools"
cp -p "$SWIFT_BIN" "$APP_BUNDLE/Contents/MacOS/$APP_NAME"
chmod 755 "$APP_BUNDLE/Contents/MacOS/$APP_NAME"
cp -p "$CLI_BIN" "$APP_BUNDLE/Contents/MacOS/vulmet-cli"
chmod 755 "$APP_BUNDLE/Contents/MacOS/vulmet-cli"
if [ "$(stat -f %i "$APP_BUNDLE/Contents/MacOS/$APP_NAME")" = "$(stat -f %i "$APP_BUNDLE/Contents/MacOS/vulmet-cli")" ]; then
  echo "build-app: FATAL case-insensitive filename collision between $APP_NAME and vulmet-cli" >&2
  exit 1
fi
cp -p "$TMP_ICON/AppIcon.icns" "$APP_BUNDLE/Contents/Resources/AppIcon.icns"
MANGOHUD_DEST="$APP_BUNDLE/Contents/Resources/layers/mangohud/explicit_layer.d"
mkdir -p "$MANGOHUD_DEST"
cp "$MANGOHUD_MANIFEST" "$MANGOHUD_LIBRARY" "$MANGOHUD_DEST/"
cp "$MANGOHUD_LICENSE" "$APP_BUNDLE/Contents/Resources/share/MangoHud-LICENSE"
echo "  Bundled MangoHud from $MANGOHUD_LAYER_DIR"
cp -p "$BUNDLED_WINETRICKS" "$APP_BUNDLE/Contents/Resources/tools/winetricks"
chmod 755 "$APP_BUNDLE/Contents/Resources/tools/winetricks"
if [ -f "$BUNDLED_GFX_PROBE" ]; then
  cp -p "$BUNDLED_GFX_PROBE" "$APP_BUNDLE/Contents/Resources/tools/vulmet-probe.exe"
  chmod 755 "$APP_BUNDLE/Contents/Resources/tools/vulmet-probe.exe"
fi
if [ -f "$BUNDLED_VKD3D_ARCHIVE" ]; then
  mkdir -p "$APP_BUNDLE/Contents/Resources/layers"
  cp -p "$BUNDLED_VKD3D_ARCHIVE" "$APP_BUNDLE/Contents/Resources/layers/"
  [ -f "${BUNDLED_VKD3D_ARCHIVE}.sha256" ] && cp -p "${BUNDLED_VKD3D_ARCHIVE}.sha256" "$APP_BUNDLE/Contents/Resources/layers/"
fi
# Bundle open-source LGPL-2.1 amdxc64.dll FSR 4 shim if build script & llvm-mingw are available (never committed to Git).
if [ -x "$REPO_ROOT/scripts/fsr4-amdxc64/build-amdxc64.sh" ]; then
  FSR4_SHIM_OUT="$STAGE_DIR/fsr4-shim"
  if "$REPO_ROOT/scripts/fsr4-amdxc64/build-amdxc64.sh" --out-dir "$FSR4_SHIM_OUT" >/dev/null 2>&1 && [ -f "$FSR4_SHIM_OUT/amdxc64.dll" ]; then
    mkdir -p "$APP_BUNDLE/Contents/Resources/FSR4Shim/x64"
    cp -p "$FSR4_SHIM_OUT/amdxc64.dll" "$APP_BUNDLE/Contents/Resources/FSR4Shim/x64/amdxc64.dll"
  fi
fi
# Bundle open-source LGPL-2.1 AMD AGS/ADL compatibility shims if build script & llvm-mingw are available.
if [ -x "$REPO_ROOT/scripts/amd-ags-adl/build-amd-ags-adl.sh" ]; then
  AMD_SHIM_OUT="$STAGE_DIR/amd-ags-adl"
  if "$REPO_ROOT/scripts/amd-ags-adl/build-amd-ags-adl.sh" --out-dir "$AMD_SHIM_OUT" >/dev/null 2>&1 \
     && [ -f "$AMD_SHIM_OUT/x86_64-windows/amd_ags_x64.dll" ]; then
    mkdir -p "$APP_BUNDLE/Contents/Resources/AMDShim/x86_64-windows"
    cp -p "$AMD_SHIM_OUT/x86_64-windows/"*.dll "$APP_BUNDLE/Contents/Resources/AMDShim/x86_64-windows/"
  fi
fi
# Bundle open-source LGPL-2.1 macOS winemac.drv pinned-cursor input shim.
if [ -x "$REPO_ROOT/scripts/macdrv-input-shim/build-macdrv-input-shim.sh" ]; then
  MACDRV_SHIM_OUT="$STAGE_DIR/macdrv-input-shim"
  if "$REPO_ROOT/scripts/macdrv-input-shim/build-macdrv-input-shim.sh" --out-dir "$MACDRV_SHIM_OUT" >/dev/null 2>&1 \
     && [ -f "$MACDRV_SHIM_OUT/libvulmet_macdrv_input.dylib" ]; then
    mkdir -p "$APP_BUNDLE/Contents/Resources/MacDrvInputShim"
    cp -p "$MACDRV_SHIM_OUT/libvulmet_macdrv_input.dylib" "$APP_BUNDLE/Contents/Resources/MacDrvInputShim/libvulmet_macdrv_input.dylib"
    SHIM_VER="$(sed -n 's/^BUILD_VERSION="\([^"]*\)"/\1/p' "$REPO_ROOT/scripts/macdrv-input-shim/build-macdrv-input-shim.sh" | head -n 1)"
    if [ -n "$SHIM_VER" ]; then
      printf '%s\n' "$SHIM_VER" > "$APP_BUNDLE/Contents/Resources/MacDrvInputShim/version.txt"
    fi
  fi
fi
# Bundle virtual XInput gamepad DLLs for automated testing if build script & llvm-mingw are available (never committed to Git).
if [ -x "$REPO_ROOT/scripts/virtual-gamepad/build-virtual-gamepad.sh" ]; then
  VGP_OUT="$STAGE_DIR/virtual-gamepad"
  if "$REPO_ROOT/scripts/virtual-gamepad/build-virtual-gamepad.sh" --out-dir "$VGP_OUT" >/dev/null 2>&1 \
     && [ -f "$VGP_OUT/x86_64-windows/xinput1_3.dll" ] \
     && [ -f "$VGP_OUT/x86_64-windows/xinput1_4.dll" ] \
     && [ -f "$VGP_OUT/x86_64-windows/xinput9_1_0.dll" ]; then
    mkdir -p "$APP_BUNDLE/Contents/Resources/tools/virtual-gamepad/x86_64-windows"
    cp -p "$VGP_OUT/x86_64-windows/xinput1_3.dll" \
          "$VGP_OUT/x86_64-windows/xinput1_4.dll" \
          "$VGP_OUT/x86_64-windows/xinput9_1_0.dll" \
          "$APP_BUNDLE/Contents/Resources/tools/virtual-gamepad/x86_64-windows/"
    echo "  Bundled virtual-gamepad XInput DLLs (xinput1_3, xinput1_4, xinput9_1_0)."
  fi
fi
cp -p "$REPO_ROOT/LICENSE" "$APP_BUNDLE/Contents/Resources/share/Vulmet-LICENSE"
cp -p "$REPO_ROOT/README.md" "$APP_BUNDLE/Contents/Resources/share/Vulmet-README.md"

EMBED_DOCTOR=""
EMBED_WINEMETAL=""
if [ -n "$RUNTIME_DIR" ] || [ -n "$CLI_DIR" ]; then
  [ -n "$RUNTIME_DIR" ] && [ -n "$CLI_DIR" ] || {
    echo "build-app: --runtime-dir and --cli-dir must both be set (or pass --d3dmetal-dir)" >&2
    exit 2
  }
  mkdir -p \
    "$APP_BUNDLE/Contents/Resources/bin" \
    "$APP_BUNDLE/Contents/Resources/bin/steam-wrapper" \
    "$APP_BUNDLE/Contents/Resources/runtime/x86_64-windows" \
    "$APP_BUNDLE/Contents/Resources/runtime/x86_64-unix"

  # External repo artifact names from Tesget512/GPTK_For_x86 (do not rename).
  for tool in gptk-x86 gameportingtoolkit-x86 gptk-x86-doctor; do
    [ -f "$CLI_DIR/$tool" ] || { echo "build-app: missing CLI file $CLI_DIR/$tool" >&2; exit 1; }
    cp -p "$CLI_DIR/$tool" "$APP_BUNDLE/Contents/Resources/bin/$tool"
    chmod 755 "$APP_BUNDLE/Contents/Resources/bin/$tool"
  done
  EMBED_DOCTOR="$APP_BUNDLE/Contents/Resources/bin/gptk-x86-doctor"
  # External Python helper package shipped inside Tesget512/GPTK_For_x86 CLI dir (do not rename).
  if [ -d "$CLI_DIR/port86_core" ]; then
    rm -rf "$APP_BUNDLE/Contents/Resources/bin/port86_core"
    mkdir -p "$APP_BUNDLE/Contents/Resources/bin/port86_core"
    find "$CLI_DIR/port86_core" -maxdepth 1 -type f -name '*.py' \
      -exec cp -p {} "$APP_BUNDLE/Contents/Resources/bin/port86_core/" \;
  fi
  if [ -d "$CLI_DIR/steam-wrapper" ]; then
    for steam_asset in "$CLI_DIR/steam-wrapper/"*.exe "$CLI_DIR/steam-wrapper/"*.dll; do
      [ -f "$steam_asset" ] && cp -p "$steam_asset" "$APP_BUNDLE/Contents/Resources/bin/steam-wrapper/"
    done
  fi

  DLL_LIST="d3d10core.dll d3d11.dll d3d12.dll d3d12core.dll dxgi.dll nvapi64.dll nvngx.dll winemetal.dll"
  for dll in $DLL_LIST; do
    [ -f "$RUNTIME_DIR/x86_64-windows/$dll" ] || { echo "build-app: missing $RUNTIME_DIR/x86_64-windows/$dll" >&2; exit 1; }
    cp -p "$RUNTIME_DIR/x86_64-windows/$dll" "$APP_BUNDLE/Contents/Resources/runtime/x86_64-windows/$dll"
  done
  [ -f "$RUNTIME_DIR/x86_64-unix/winemetal.so" ] || { echo "build-app: missing $RUNTIME_DIR/x86_64-unix/winemetal.so" >&2; exit 1; }
  EMBED_WINEMETAL="$APP_BUNDLE/Contents/Resources/runtime/x86_64-unix/winemetal.so"
  cp -p "$RUNTIME_DIR/x86_64-unix/winemetal.so" "$EMBED_WINEMETAL"

  if [ -n "$D3DMETAL_DIR" ] && [ -d "$D3DMETAL_DIR/share" ]; then
    cp -p "$D3DMETAL_DIR/share/"* "$APP_BUNDLE/Contents/Resources/share/" 2>/dev/null || true
  fi
fi

cat > "$APP_BUNDLE/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>${APP_DISPLAY_NAME}</string>
    <key>CFBundleDisplayName</key><string>${APP_DISPLAY_NAME}</string>
    <key>CFBundleIdentifier</key><string>${BUNDLE_ID}</string>
    <key>CFBundleExecutable</key><string>${APP_NAME}</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>${SHORT_VER}</string>
    <key>CFBundleVersion</key><string>${BUNDLE_VERSION}</string>
    <key>VulmetBuildVersion</key><string>${VER_SAFE}</string>
    <key>VulmetGitCommit</key><string>${SHORT_SHA}</string>
    <key>CFBundleDevelopmentRegion</key><string>zh_CN</string>
    <key>CFBundleLocalizations</key>
    <array>
        <string>zh_CN</string>
        <string>en</string>
    </array>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>LSApplicationCategoryType</key><string>public.app-category.games</string>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSHumanReadableCopyright</key><string>GPL-3.0-only (Combined bundle also carries GPL-3.0 / LGPL-2.1-or-later components)</string>
EOF

# Candidate builds omit document associations so Spotlight and Finder "Open With" never show duplicates.
# Primary builds declare only .exe via macOS CoreTypes' exported com.microsoft.windows-executable (Alternate)
# and never import UTIs for .bat/.cmd/.msi so text editors and archive tools remain default handlers.
if [ -z "$CANDIDATE" ]; then
cat >> "$APP_BUNDLE/Contents/Info.plist" <<'EOF'
    <key>CFBundleDocumentTypes</key>
    <array>
        <dict>
            <key>CFBundleTypeName</key><string>Windows Executable</string>
            <key>CFBundleTypeRole</key><string>Viewer</string>
            <key>LSHandlerRank</key><string>Alternate</string>
            <key>LSItemContentTypes</key>
            <array>
                <string>com.microsoft.windows-executable</string>
            </array>
        </dict>
    </array>
EOF
fi

cat >> "$APP_BUNDLE/Contents/Info.plist" <<'EOF'
</dict>
</plist>
EOF

echo "[4/5] Ad-hoc signing bundle (inside-out)..."
# Resources are sealed as data, so verify the embedded Mach-O explicitly too.
PATH="$SYS_PATH" codesign --force -s - "$MANGOHUD_DEST/libMangoHud.dylib"
[ -n "$EMBED_DOCTOR" ] && PATH="$SYS_PATH" codesign --force -s - "$EMBED_DOCTOR"
[ -n "$EMBED_WINEMETAL" ] && PATH="$SYS_PATH" codesign --force -s - "$EMBED_WINEMETAL"
PATH="$SYS_PATH" codesign --force -s - "$APP_BUNDLE/Contents/MacOS/vulmet-cli"
PATH="$SYS_PATH" codesign --force -s - "$APP_BUNDLE/Contents/MacOS/$APP_NAME"
PATH="$SYS_PATH" codesign --force -s - "$APP_BUNDLE"
[ -n "$EMBED_DOCTOR" ] && PATH="$SYS_PATH" codesign --verify --strict "$EMBED_DOCTOR"
[ -n "$EMBED_WINEMETAL" ] && PATH="$SYS_PATH" codesign --verify --strict "$EMBED_WINEMETAL"
PATH="$SYS_PATH" codesign --verify --strict "$APP_BUNDLE/Contents/MacOS/vulmet-cli"
PATH="$SYS_PATH" codesign --verify --strict --verbose=2 "$MANGOHUD_DEST/libMangoHud.dylib"
PATH="$SYS_PATH" codesign --verify --deep --strict "$APP_BUNDLE"

echo "[5/5] Packaging $ZIP_PATH..."
rm -f "$ZIP_PATH" "${ZIP_PATH}.sha256"
ditto -c -k --sequesterRsrc --keepParent "$APP_BUNDLE" "$ZIP_PATH"
(
  cd "$DIST_ROOT"
  shasum -a 256 "$ZIP_NAME" > "${ZIP_NAME}.sha256"
)

LSREGISTER="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"

# Never leave stale .app bundles inside dist/ (prevents duplicate Spotlight & Launch Services entries).
for stale_dist_app in "$DIST_ROOT"/*.app; do
  if [ -e "$stale_dist_app" ]; then
    [ -x "$LSREGISTER" ] && "$LSREGISTER" -u "$stale_dist_app" >/dev/null 2>&1 || true
    rm -rf "$stale_dist_app"
  fi
done

INSTALLED_APP=""
if [ "$INSTALL_APP" -eq 1 ]; then
  mkdir -p "$INSTALL_DIR"
  INSTALLED_APP="${INSTALL_DIR}/${APP_DISPLAY_NAME}.app"
  echo "[6/6] Atomically installing to $INSTALLED_APP and refreshing Launch Services..."
  INSTALL_STAGE=$(mktemp -d "${INSTALL_DIR}/.${APP_NAME}.install.XXXXXX")
  STAGED_TARGET="${INSTALL_STAGE}/${APP_DISPLAY_NAME}.app"
  ditto "$APP_BUNDLE" "$STAGED_TARGET"
  PATH="$SYS_PATH" codesign --verify --deep --strict "$STAGED_TARGET"

  PREV_BACKUP="${INSTALL_STAGE}/previous.app"
  if [ -e "$INSTALLED_APP" ]; then
    mv "$INSTALLED_APP" "$PREV_BACKUP"
  fi
  if mv "$STAGED_TARGET" "$INSTALLED_APP"; then
    rm -rf "$INSTALL_STAGE"
    INSTALL_STAGE=""
  else
    if [ -e "$PREV_BACKUP" ]; then
      mv "$PREV_BACKUP" "$INSTALLED_APP" || true
    fi
    echo "build-app: atomic install failed for $INSTALLED_APP" >&2
    exit 1
  fi

  PATH="$SYS_PATH" codesign --verify --deep --strict "$INSTALLED_APP"
  if [ -x "$LSREGISTER" ]; then
    "$LSREGISTER" -u "$APP_BUNDLE" >/dev/null 2>&1 || true
    "$LSREGISTER" -u "$DIST_ROOT/Vulmet.app" >/dev/null 2>&1 || true
    "$LSREGISTER" -u "$DIST_ROOT/Port86.app" >/dev/null 2>&1 || true
    "$LSREGISTER" -u "/Applications/Port86.app" >/dev/null 2>&1 || true
    "$LSREGISTER" -u "$HOME/Applications/Port86.app" >/dev/null 2>&1 || true
    if [ "$INSTALL_DIR" = "/Applications" ]; then
      "$LSREGISTER" -u "$HOME/Applications/Vulmet.app" >/dev/null 2>&1 || true
    fi
    if [ -z "$CANDIDATE" ] && command -v mdfind >/dev/null 2>&1; then
      mdfind "kMDItemCFBundleIdentifier == '${BUNDLE_ID}'" 2>/dev/null | while IFS= read -r other_app; do
        if [ -n "$other_app" ] && [ "$other_app" != "$INSTALLED_APP" ]; then
          "$LSREGISTER" -u "$other_app" >/dev/null 2>&1 || true
        fi
      done
    fi
    "$LSREGISTER" -gc >/dev/null 2>&1 || true
    "$LSREGISTER" -f "$INSTALLED_APP" >/dev/null 2>&1 || true
  fi
fi

echo "Vulmet App Ready:"
if [ -n "$INSTALLED_APP" ]; then
  echo "  App    : $INSTALLED_APP"
else
  echo "  App    : (not installed; pass --install to deploy to /Applications)"
fi
echo "  Zip    : $ZIP_PATH"
echo "  SHA256 : $(cat "${ZIP_PATH}.sha256")"
