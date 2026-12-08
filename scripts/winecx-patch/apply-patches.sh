#!/usr/bin/env bash
set -euo pipefail

REPO_DIR=""
PATCH_DIR="$(cd "$(dirname "$0")" && pwd)/patches"
DRY_RUN=0
STRICT_EMPTY=0

usage() {
  cat <<'EOF'
Usage: apply-patches.sh --repo <wine-source-dir> [options]

Validate and apply ordered *.patch / *.diff files to a Wine source tree.

Options:
  --repo <dir>         Target Wine source tree (required)
  --patch-dir <dir>    Directory containing ordered patch files (default: scripts/winecx-patch/patches)
  --strict-empty       Fail if no patch files are found in --patch-dir
  --dry-run            Validate patch queue without modifying the source tree
  -h, --help           Show this help message
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --repo)
      REPO_DIR="${2:-}"
      shift 2
      ;;
    --patch-dir)
      PATCH_DIR="${2:-}"
      shift 2
      ;;
    --strict-empty)
      STRICT_EMPTY=1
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
      echo "[apply-patches] Unknown option: $1" >&2
      usage >&2
      exit 2
      ;;
  esac
done

if [[ -z "$REPO_DIR" ]]; then
  echo "[apply-patches] Error: --repo <dir> is required." >&2
  exit 2
fi

if [[ ! -d "$PATCH_DIR" ]]; then
  echo "[apply-patches] Error: patch directory not found: $PATCH_DIR" >&2
  exit 2
fi

if [[ "$DRY_RUN" -eq 0 && ! -d "$REPO_DIR" ]]; then
  echo "[apply-patches] Error: target repo directory not found: $REPO_DIR" >&2
  exit 2
fi

PATCH_FILES=()
while IFS= read -r line; do
  [[ -n "$line" ]] && PATCH_FILES+=("$line")
done < <(find "$PATCH_DIR" -maxdepth 1 -type f \( -name '*.patch' -o -name '*.diff' \) | LC_ALL=C sort)

echo "[apply-patches] repo=$REPO_DIR patch_dir=$PATCH_DIR count=${#PATCH_FILES[@]} dry_run=$DRY_RUN"

if [[ "${#PATCH_FILES[@]}" -eq 0 ]]; then
  if [[ "$STRICT_EMPTY" -eq 1 ]]; then
    echo "[apply-patches] Error: no *.patch or *.diff files found in $PATCH_DIR" >&2
    exit 1
  fi
  echo "[apply-patches] No patch files queued; nothing to apply."
  exit 0
fi

USE_GIT=0
if [[ -d "$REPO_DIR/.git" ]]; then
  USE_GIT=1
fi

for patch_file in "${PATCH_FILES[@]}"; do
  name="$(basename "$patch_file")"
  if [[ "$DRY_RUN" -eq 1 ]]; then
    if [[ ! -d "$REPO_DIR" ]]; then
      echo "[dry-run] Would check and apply $name (repo not yet present on disk)"
    elif [[ "$USE_GIT" -eq 1 ]]; then
      echo "[dry-run] git apply --check $name"
      git -C "$REPO_DIR" apply --check "$patch_file"
    else
      echo "[dry-run] patch --dry-run -p1 < $name"
      (cd "$REPO_DIR" && patch --dry-run -p1 -N < "$patch_file")
    fi
  else
    echo "[apply-patches] Checking $name..."
    if [[ "$USE_GIT" -eq 1 ]]; then
      git -C "$REPO_DIR" apply --check "$patch_file"
      echo "[apply-patches] Applying $name..."
      git -C "$REPO_DIR" apply "$patch_file"
    else
      (cd "$REPO_DIR" && patch --dry-run -p1 -N < "$patch_file")
      echo "[apply-patches] Applying $name..."
      (cd "$REPO_DIR" && patch -p1 -N < "$patch_file")
    fi
  fi
done

echo "[apply-patches] Completed (${#PATCH_FILES[@]} patch(es))."
