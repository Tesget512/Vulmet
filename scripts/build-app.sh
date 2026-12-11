#!/bin/sh
# Standalone Vulmet bundler (zero dependency on GPTK_For_x86 parent repo).
# Supports both:
#   1) UI-only Vulmet.app (discovers gptk-x86 & D3DMetal-x86 at runtime)
#   2) All-in-one Vulmet.app via --d3dmetal-dir <extracted-D3DMetal-x86-dir>
set -eu

REPO_ROOT=$(cd "$(dirname "$0")/.." && pwd)
DIST_ROOT="$REPO_ROOT/dist"
D3DMETAL_DIR="${D3DMETAL_DIR:-}"
# Legacy compatibility: read-only fallback to PORT86_* env vars when VULMET_* is unset.
RUNTIME_DIR="${VULMET_RUNTIME_DIR:-${PORT86_RUNTIME_DIR:-}}"
CLI_DIR="${VULMET_CLI_DIR:-${PORT86_CLI_DIR:-}}"
CANDIDATE=""
INSTALL_APP=0
INSTALL_DIR="/Applications"
KEEP_DIST_APP=0

usage() {
  cat >&2 <<'EOF'
Usage: scripts/build-app.sh [options]
Options:
  --d3dmetal-dir <dir>   Extracted D3DMetal-x86 release directory (contains bin/, lib/, share/)
  --runtime-dir <dir>    Explicit runtime dir containing x86_64-windows/ & x86_64-unix/
  --cli-dir <dir>        Explicit CLI dir containing gptk-x86, gameportingtoolkit-x86, gptk-x86-doctor
  --out-dir <dir>        Output directory (default: ./dist)
  --candidate <label>    Optional lowercase candidate label
  --install              Install signed .app to /Applications (or --install-dir) and clean up dist/*.app
  --install-dir <dir>    Target directory for --install (default: /Applications)
  --keep-dist-app        Keep dist/Vulmet.app after --install (default: remove to prevent duplicate icons)
  -h, --help             Show this help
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
      KEEP_DIST_APP=1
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
if [ -n "${RELEASE_VERSION:-}" ]; then
  VER="$RELEASE_VERSION"
else
  SHORT_SHA=$(git -C "$REPO_ROOT" rev-parse --short HEAD 2>/dev/null || echo "unknown")
  if DESCR=$(git -C "$REPO_ROOT" describe --tags --match 'v*' --dirty 2>/dev/null); then
    case "$DESCR" in
      *-*) VER="v0.1.0-preview-${SHORT_SHA}" ;;
      *) VER="$DESCR" ;;
    esac
  else
    VER="v0.1.0-preview-${SHORT_SHA}"
  fi
fi
VER_SAFE=$(printf "%s" "$VER" | tr '/' '_')
SHORT_VER=$(printf "%s" "$VER" | sed 's/^v//' | cut -d'-' -f1)
[ -n "$SHORT_VER" ] || SHORT_VER="0.1.0"

APP_NAME="Vulmet"
APP_DISPLAY_NAME="$APP_NAME"
BUNDLE_ID="com.tesget512.vulmet"
if [ -n "$CANDIDATE" ]; then
  APP_DISPLAY_NAME="$APP_NAME ($CANDIDATE)"
  BUNDLE_ID="$BUNDLE_ID.candidate.$CANDIDATE"
  VER_SAFE="$VER_SAFE-$CANDIDATE"
fi
APP_BUNDLE="$DIST_ROOT/${APP_DISPLAY_NAME}.app"
ZIP_NAME="Vulmet-${VER_SAFE}-macos-x86_64.zip"
ZIP_PATH="$DIST_ROOT/$ZIP_NAME"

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

echo "[1/5] Building Vulmet SwiftUI release binary (x86_64)..."
(
  cd "$REPO_ROOT"
  PATH="$SYS_PATH" xcrun -sdk macosx swift build -c release --arch x86_64
)
SWIFT_BIN=$(cd "$REPO_ROOT" && PATH="$SYS_PATH" xcrun -sdk macosx swift build -c release --arch x86_64 --show-bin-path)/Vulmet
[ -x "$SWIFT_BIN" ] || { echo "build-app: missing built executable $SWIFT_BIN" >&2; exit 1; }

echo "[2/5] Generating AppIcon.icns..."
TMP_ICON=$(mktemp -d "${TMPDIR:-/tmp}/vulmet-icon.XXXXXX")
trap 'rm -rf "$TMP_ICON"' EXIT
PATH="$SYS_PATH" xcrun -sdk macosx swift "$REPO_ROOT/scripts/make-app-icon.swift" "$TMP_ICON/AppIcon.icns"
PATH="$SYS_PATH" "$REPO_ROOT/scripts/build-wine-app.sh" "$TMP_ICON/Wine.app"

echo "[3/5] Assembling ${APP_BUNDLE}..."
rm -rf "$APP_BUNDLE"
mkdir -p "$APP_BUNDLE/Contents/MacOS" "$APP_BUNDLE/Contents/Resources/share" "$APP_BUNDLE/Contents/Resources/tools"
cp -p "$SWIFT_BIN" "$APP_BUNDLE/Contents/MacOS/$APP_NAME"
chmod 755 "$APP_BUNDLE/Contents/MacOS/$APP_NAME"
cp -p "$TMP_ICON/AppIcon.icns" "$APP_BUNDLE/Contents/Resources/AppIcon.icns"
cp -R "$TMP_ICON/Wine.app" "$APP_BUNDLE/Contents/Resources/Wine.app"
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
    <key>CFBundleVersion</key><string>${VER_SAFE}</string>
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
            <key>CFBundleTypeExtensions</key>
            <array>
                <string>exe</string>
            </array>
        </dict>
        <dict>
            <key>CFBundleTypeName</key><string>Windows Installer Package</string>
            <key>CFBundleTypeRole</key><string>Viewer</string>
            <key>LSHandlerRank</key><string>Alternate</string>
            <key>LSItemContentTypes</key>
            <array>
                <string>com.microsoft.msi-installer</string>
            </array>
            <key>CFBundleTypeExtensions</key>
            <array>
                <string>msi</string>
            </array>
        </dict>
        <dict>
            <key>CFBundleTypeName</key><string>Windows Batch Script</string>
            <key>CFBundleTypeRole</key><string>Viewer</string>
            <key>LSHandlerRank</key><string>Alternate</string>
            <key>LSItemContentTypes</key>
            <array>
                <string>com.microsoft.windows-batch-script</string>
            </array>
            <key>CFBundleTypeExtensions</key>
            <array>
                <string>bat</string>
                <string>cmd</string>
            </array>
        </dict>
    </array>
    <key>UTImportedTypeDeclarations</key>
    <array>
        <dict>
            <key>UTTypeIdentifier</key><string>com.microsoft.windows-executable</string>
            <key>UTTypeDescription</key><string>Windows Executable</string>
            <key>UTTypeConformsTo</key>
            <array>
                <string>public.data</string>
                <string>public.executable</string>
            </array>
            <key>UTTypeTagSpecification</key>
            <dict>
                <key>public.filename-extension</key>
                <array>
                    <string>exe</string>
                </array>
            </dict>
        </dict>
        <dict>
            <key>UTTypeIdentifier</key><string>com.microsoft.msi-installer</string>
            <key>UTTypeDescription</key><string>Windows Installer Package</string>
            <key>UTTypeConformsTo</key>
            <array>
                <string>public.data</string>
            </array>
            <key>UTTypeTagSpecification</key>
            <dict>
                <key>public.filename-extension</key>
                <array>
                    <string>msi</string>
                </array>
            </dict>
        </dict>
        <dict>
            <key>UTTypeIdentifier</key><string>com.microsoft.windows-batch-script</string>
            <key>UTTypeDescription</key><string>Windows Batch Script</string>
            <key>UTTypeConformsTo</key>
            <array>
                <string>public.plain-text</string>
                <string>public.script</string>
            </array>
            <key>UTTypeTagSpecification</key>
            <dict>
                <key>public.filename-extension</key>
                <array>
                    <string>bat</string>
                    <string>cmd</string>
                </array>
            </dict>
        </dict>
    </array>
</dict>
</plist>
EOF

echo "[4/5] Ad-hoc signing bundle (inside-out)..."
PATH="$SYS_PATH" codesign --force -s - "$APP_BUNDLE/Contents/Resources/Wine.app"
[ -n "$EMBED_DOCTOR" ] && PATH="$SYS_PATH" codesign --force -s - "$EMBED_DOCTOR"
[ -n "$EMBED_WINEMETAL" ] && PATH="$SYS_PATH" codesign --force -s - "$EMBED_WINEMETAL"
PATH="$SYS_PATH" codesign --force -s - "$APP_BUNDLE"
PATH="$SYS_PATH" codesign --verify --deep --strict "$APP_BUNDLE/Contents/Resources/Wine.app"
[ -n "$EMBED_DOCTOR" ] && PATH="$SYS_PATH" codesign --verify --strict "$EMBED_DOCTOR"
[ -n "$EMBED_WINEMETAL" ] && PATH="$SYS_PATH" codesign --verify --strict "$EMBED_WINEMETAL"
PATH="$SYS_PATH" codesign --verify --deep --strict "$APP_BUNDLE"

echo "[5/5] Packaging $ZIP_PATH..."
rm -f "$ZIP_PATH" "${ZIP_PATH}.sha256"
ditto -c -k --sequesterRsrc --keepParent "$APP_BUNDLE" "$ZIP_PATH"
(
  cd "$DIST_ROOT"
  shasum -a 256 "$ZIP_NAME" > "${ZIP_NAME}.sha256"
)

LSREGISTER="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
INSTALLED_APP=""
if [ "$INSTALL_APP" -eq 1 ]; then
  mkdir -p "$INSTALL_DIR"
  INSTALLED_APP="${INSTALL_DIR}/${APP_DISPLAY_NAME}.app"
  echo "[6/6] Installing to $INSTALLED_APP and deduplicating LaunchServices..."
  rm -rf "$INSTALLED_APP"
  ditto "$APP_BUNDLE" "$INSTALLED_APP"
  PATH="$SYS_PATH" codesign --verify --deep --strict "$INSTALLED_APP"
  if [ "$KEEP_DIST_APP" -eq 0 ]; then
    [ -x "$LSREGISTER" ] && "$LSREGISTER" -u "$APP_BUNDLE" >/dev/null 2>&1 || true
    # Legacy cleanup: unregister any stale pre-rename dist/Port86.app LaunchServices entry.
    [ -x "$LSREGISTER" ] && "$LSREGISTER" -u "$DIST_ROOT/Port86.app" >/dev/null 2>&1 || true
    rm -rf "$APP_BUNDLE"
  fi
  if [ -x "$LSREGISTER" ]; then
    "$LSREGISTER" -gc >/dev/null 2>&1 || true
    "$LSREGISTER" -f "$INSTALLED_APP" >/dev/null 2>&1 || true
  fi
fi

echo "Vulmet App Ready:"
if [ -n "$INSTALLED_APP" ]; then
  echo "  App    : $INSTALLED_APP"
else
  echo "  App    : $APP_BUNDLE"
fi
echo "  Zip    : $ZIP_PATH"
echo "  SHA256 : $(cat "${ZIP_PATH}.sha256")"
