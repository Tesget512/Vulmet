#!/bin/sh
set -eu

REPO_ROOT=$(cd "$(dirname "$0")/.." && pwd)
OUT_APP=${1:-"$REPO_ROOT/dist/Wine.app"}
DEVELOPER_DIR=${DEVELOPER_DIR:-/Library/Developer/CommandLineTools}
export DEVELOPER_DIR
PATH=/usr/bin:/bin:/usr/sbin:/sbin
export PATH

cd "$REPO_ROOT"
xcrun swift build -c release --arch x86_64 --product WineActivator
BIN=$(xcrun swift build -c release --arch x86_64 --show-bin-path)/WineActivator
[ -x "$BIN" ] || { echo "build-wine-app: missing $BIN" >&2; exit 1; }

rm -rf "$OUT_APP"
mkdir -p "$OUT_APP/Contents/MacOS"
cp -p "$BIN" "$OUT_APP/Contents/MacOS/WineActivator"

cat > "$OUT_APP/Contents/Info.plist" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>Wine</string>
    <key>CFBundleDisplayName</key><string>Wine</string>
    <key>CFBundleIdentifier</key><string>com.tesget512.vulmet.wine-activator</string>
    <key>CFBundleExecutable</key><string>WineActivator</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>1.0</string>
    <key>CFBundleVersion</key><string>1</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>LSUIElement</key><true/>
</dict>
</plist>
EOF

codesign --force -s - "$OUT_APP"
codesign --verify --deep --strict "$OUT_APP"
printf '%s\n' "Wine app ready: $OUT_APP"
