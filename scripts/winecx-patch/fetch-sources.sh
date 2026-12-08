#!/usr/bin/env bash
set -euo pipefail

DEFAULT_PROXY="http://127.0.0.1:7890"
UPSTREAM_WINE_REPO="https://gitlab.winehq.org/wine/wine.git"
UPSTREAM_WINE_MIRROR="https://github.com/wine-mirror/wine.git"
CROSSOVER_FOSS_URL="https://media.codeweavers.com/pub/crossover/source/crossover-sources-26.3.0.tar.gz"

SOURCE_KIND="upstream-wine"
REF="wine-12.0-rc1"
DEST_DIR=""
PROXY_URL=""
NO_PROXY_AUTO=0
DRY_RUN=0

usage() {
  cat <<'EOF'
Usage: fetch-sources.sh [options]

Fetch upstream Wine (e.g. wine-12.0-rc1 / wine-11.23) or CrossOver 26.3 FOSS sources
for macOS WineCX patching.

Options:
  --source <upstream-wine|crossover-26.3>  Source baseline to fetch (default: upstream-wine)
  --ref <git-ref>                          Git tag/branch for upstream-wine (default: wine-12.0-rc1)
  --dest <dir>                             Target directory (required)
  --proxy <url>                            Explicit HTTP/HTTPS proxy (default: auto-detect http://127.0.0.1:7890)
  --no-proxy                               Disable automatic local proxy probing
  --dry-run                                Print planned commands without network or disk writes
  -h, --help                               Show this help message
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --source)
      SOURCE_KIND="${2:-}"
      shift 2
      ;;
    --ref)
      REF="${2:-}"
      shift 2
      ;;
    --dest)
      DEST_DIR="${2:-}"
      shift 2
      ;;
    --proxy)
      PROXY_URL="${2:-}"
      shift 2
      ;;
    --no-proxy)
      NO_PROXY_AUTO=1
      shift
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
      echo "[fetch-sources] Unknown option: $1" >&2
      usage >&2
      exit 2
      ;;
  esac
done

if [[ -z "$DEST_DIR" ]]; then
  echo "[fetch-sources] Error: --dest <dir> is required." >&2
  exit 2
fi

if [[ "$SOURCE_KIND" != "upstream-wine" && "$SOURCE_KIND" != "crossover-26.3" ]]; then
  echo "[fetch-sources] Error: --source must be 'upstream-wine' or 'crossover-26.3'." >&2
  exit 2
fi

resolve_proxy() {
  if [[ -n "$PROXY_URL" ]]; then
    echo "$PROXY_URL"
    return 0
  fi
  if [[ "$NO_PROXY_AUTO" -eq 1 ]]; then
    echo ""
    return 0
  fi
  if [[ -n "${https_proxy:-}" ]]; then
    echo "$https_proxy"
    return 0
  fi
  if [[ -n "${HTTPS_PROXY:-}" ]]; then
    echo "$HTTPS_PROXY"
    return 0
  fi
  if nc -z -G 1 127.0.0.1 7890 >/dev/null 2>&1; then
    echo "$DEFAULT_PROXY"
    return 0
  fi
  echo ""
}

EFFECTIVE_PROXY="$(resolve_proxy)"
echo "[fetch-sources] source=$SOURCE_KIND ref=$REF dest=$DEST_DIR proxy=${EFFECTIVE_PROXY:-direct} dry_run=$DRY_RUN"

if [[ "$DRY_RUN" -eq 1 ]]; then
  if [[ "$SOURCE_KIND" == "upstream-wine" ]]; then
    echo "[dry-run] Would shallow-clone ref '$REF' from $UPSTREAM_WINE_REPO (fallback: $UPSTREAM_WINE_MIRROR) into '$DEST_DIR'"
  else
    echo "[dry-run] Would download $CROSSOVER_FOSS_URL and extract into '$DEST_DIR'"
  fi
  exit 0
fi

if [[ -n "$EFFECTIVE_PROXY" ]]; then
  export http_proxy="$EFFECTIVE_PROXY"
  export https_proxy="$EFFECTIVE_PROXY"
  export HTTP_PROXY="$EFFECTIVE_PROXY"
  export HTTPS_PROXY="$EFFECTIVE_PROXY"
fi

mkdir -p "$(dirname "$DEST_DIR")"

if [[ "$SOURCE_KIND" == "upstream-wine" ]]; then
  if [[ -d "$DEST_DIR/.git" ]]; then
    echo "[fetch-sources] Updating existing git checkout at $DEST_DIR..."
    git -C "$DEST_DIR" fetch --depth 1 origin "refs/tags/$REF:refs/tags/$REF" || git -C "$DEST_DIR" fetch --depth 1 origin "$REF"
    git -C "$DEST_DIR" checkout -f "$REF"
  else
    echo "[fetch-sources] Cloning $REF from $UPSTREAM_WINE_REPO..."
    if ! git clone --depth 1 --branch "$REF" "$UPSTREAM_WINE_REPO" "$DEST_DIR"; then
      echo "[fetch-sources] Primary remote failed, falling back to $UPSTREAM_WINE_MIRROR..."
      rm -rf "$DEST_DIR"
      git clone --depth 1 --branch "$REF" "$UPSTREAM_WINE_MIRROR" "$DEST_DIR"
    fi
  fi
  echo "[fetch-sources] Ready: $(git -C "$DEST_DIR" rev-parse --short HEAD) ($REF)"
else
  mkdir -p "$DEST_DIR"
  ARCHIVE_PATH="$DEST_DIR/crossover-sources-26.3.0.tar.gz"
  CURL_ARGS=(-fSL --retry 3 --connect-timeout 20)
  if [[ -n "$EFFECTIVE_PROXY" ]]; then
    CURL_ARGS+=(-x "$EFFECTIVE_PROXY")
  fi
  echo "[fetch-sources] Downloading CrossOver 26.3 FOSS archive..."
  curl "${CURL_ARGS[@]}" -o "$ARCHIVE_PATH" "$CROSSOVER_FOSS_URL"
  echo "[fetch-sources] Extracting archive into $DEST_DIR..."
  /usr/bin/tar -xf "$ARCHIVE_PATH" -C "$DEST_DIR"
  echo "[fetch-sources] Ready: $DEST_DIR"
fi
