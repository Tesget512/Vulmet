#!/usr/bin/env bash
set -euo pipefail

WINE_TREE=""
FRAMEWORKS_DIR=""
TAG=""
OUT_DIR="dist/engines"
DISPLAY_NAME=""
CHANNEL="winecx-patched"
SUPPORTS_MSYNC="true"
SUPPORTS_D3DMETAL="true"
HAS_GSTREAMER="true"
DRY_RUN=0

usage() {
  cat <<'EOF'
Usage: package-port86-engine.sh --wine-tree <dir> --tag <tag> [options]

Package a compiled macOS Wine tree into a Port86 one-click importable archive:
  winecx-patched-<tag>-macos-x64.tar.xz
  winecx-patched-<tag>-macos-x64.tar.xz.sha256
  port86-engine.json

Options:
  --wine-tree <dir>            Compiled Wine prefix tree containing bin/wine or bin/wine64 (required)
  --tag <tag>                  Release/build tag, e.g. 12.0-rc1-cx1 or 11.0-cx26.3-p1 (required)
  --frameworks-dir <dir>       Optional bundled Frameworks directory
  --out-dir <dir>              Output directory (default: dist/engines)
  --display-name <name>        Human-readable engine display name
  --channel <channel>          Engine channel metadata (default: winecx-patched)
  --msync <true|false>         Whether this build supports msync (default: true)
  --d3dmetal <true|false>      Whether this build supports D3DMetal ABI (default: true)
  --gstreamer <true|false>     Whether this build includes GStreamer (default: true)
  --dry-run                    Validate arguments and print packaging plan without writing files
  -h, --help                   Show this help message
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --wine-tree)
      WINE_TREE="${2:-}"
      shift 2
      ;;
    --tag)
      TAG="${2:-}"
      shift 2
      ;;
    --frameworks-dir)
      FRAMEWORKS_DIR="${2:-}"
      shift 2
      ;;
    --out-dir)
      OUT_DIR="${2:-}"
      shift 2
      ;;
    --display-name)
      DISPLAY_NAME="${2:-}"
      shift 2
      ;;
    --channel)
      CHANNEL="${2:-}"
      shift 2
      ;;
    --msync)
      SUPPORTS_MSYNC="${2:-}"
      shift 2
      ;;
    --d3dmetal)
      SUPPORTS_D3DMETAL="${2:-}"
      shift 2
      ;;
    --gstreamer)
      HAS_GSTREAMER="${2:-}"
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
      echo "[package-port86-engine] Unknown option: $1" >&2
      usage >&2
      exit 2
      ;;
  esac
done

if [[ -z "$WINE_TREE" || -z "$TAG" ]]; then
  echo "[package-port86-engine] Error: --wine-tree and --tag are required." >&2
  exit 2
fi

for bool_val in "$SUPPORTS_MSYNC" "$SUPPORTS_D3DMETAL" "$HAS_GSTREAMER"; do
  if [[ "$bool_val" != "true" && "$bool_val" != "false" ]]; then
    echo "[package-port86-engine] Error: boolean flags (--msync/--d3dmetal/--gstreamer) must be 'true' or 'false'." >&2
    exit 2
  fi
done

SAFE_TAG="$(echo "$TAG" | tr '/ ' '__')"
ARCHIVE_NAME="winecx-patched-${SAFE_TAG}-macos-x64.tar.xz"
ARCHIVE_PATH="${OUT_DIR}/${ARCHIVE_NAME}"
SHA_PATH="${ARCHIVE_PATH}.sha256"
META_PATH="${OUT_DIR}/port86-engine.json"

if [[ -z "$DISPLAY_NAME" ]]; then
  DISPLAY_NAME="WineCX Patched (${TAG})"
fi

echo "[package-port86-engine] wine_tree=$WINE_TREE tag=$TAG out=$ARCHIVE_PATH dry_run=$DRY_RUN"

if [[ "$DRY_RUN" -eq 1 ]]; then
  echo "[dry-run] Would stage engine/ (+ optional frameworks/) and port86-engine.json (channel=$CHANNEL, msync=$SUPPORTS_MSYNC, d3dmetal=$SUPPORTS_D3DMETAL, gstreamer=$HAS_GSTREAMER)"
  echo "[dry-run] Would emit:"
  echo "  - $ARCHIVE_PATH"
  echo "  - $SHA_PATH"
  echo "  - $META_PATH"
  exit 0
fi

if [[ ! -d "$WINE_TREE" ]]; then
  echo "[package-port86-engine] Error: wine tree directory not found: $WINE_TREE" >&2
  exit 1
fi

WINE_BIN=""
for cand in "bin/wine" "bin/wine64" "bin/wineloader"; do
  if [[ -x "$WINE_TREE/$cand" ]]; then
    WINE_BIN="$WINE_TREE/$cand"
    break
  fi
done

if [[ -z "$WINE_BIN" ]]; then
  echo "[package-port86-engine] Error: no executable bin/wine, bin/wine64, or bin/wineloader found in $WINE_TREE" >&2
  exit 1
fi

DETECTED_VERSION="$("$WINE_BIN" --version 2>/dev/null | head -n 1 | sed -E 's/^wine-//' || true)"
if [[ -z "$DETECTED_VERSION" ]]; then
  DETECTED_VERSION="$TAG"
fi

mkdir -p "$OUT_DIR"
STAGING_DIR="$(mktemp -d "${TMPDIR:-/tmp}/port86-winecx-pkg.XXXXXX")"
trap 'rm -rf "$STAGING_DIR"' EXIT

cp -R "$WINE_TREE" "$STAGING_DIR/engine"
FRAMEWORKS_SUBDIR=""
if [[ -n "$FRAMEWORKS_DIR" ]]; then
  if [[ ! -d "$FRAMEWORKS_DIR" ]]; then
    echo "[package-port86-engine] Error: frameworks directory not found: $FRAMEWORKS_DIR" >&2
    exit 1
  fi
  cp -R "$FRAMEWORKS_DIR" "$STAGING_DIR/frameworks"
  FRAMEWORKS_SUBDIR="frameworks"
fi

INSTALLED_AT="$(date +%s)"
cat > "$STAGING_DIR/port86-engine.json" <<EOF
{
  "channel": "${CHANNEL}",
  "display_name": "${DISPLAY_NAME}",
  "flavor": "winecx",
  "frameworks_subdir": "${FRAMEWORKS_SUBDIR}",
  "has_gstreamer": ${HAS_GSTREAMER},
  "id": "winecx-patched-${SAFE_TAG}",
  "installed_at": ${INSTALLED_AT},
  "license": "LGPL-2.1+",
  "supports_d3dmetal_abi": ${SUPPORTS_D3DMETAL},
  "supports_msync": ${SUPPORTS_MSYNC},
  "tag": "${TAG}",
  "version": "${DETECTED_VERSION}",
  "wine_subdir": "engine"
}
EOF

/usr/bin/tar -cJf "$ARCHIVE_PATH" -C "$STAGING_DIR" .
SHA256="$(shasum -a 256 "$ARCHIVE_PATH" | awk '{print $1}')"
echo "${SHA256}  ${ARCHIVE_NAME}" > "$SHA_PATH"
cp "$STAGING_DIR/port86-engine.json" "$META_PATH"

echo "[package-port86-engine] Created: $ARCHIVE_PATH"
echo "[package-port86-engine] SHA-256: $SHA256"
echo "[package-port86-engine] Metadata: $META_PATH"
