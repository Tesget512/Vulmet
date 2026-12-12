#!/bin/bash
# Permanent real-machine anti-regression gate for Steam rendering via /Applications/Vulmet.app.
# Launches installed Steam through /Applications/Vulmet.app, verifies foreground activation,
# captures the Steam window via CGWindowListCopyWindowInfo + screencapture, enforces non-black
# pixel & color-variance thresholds, checks cef_log.txt/webhelper.txt for zero GPU crash loops,
# then gracefully shuts down Steam/Vulmet and verifies RESIDUAL_PROCESSES=NONE.
set -euo pipefail

APP_PATH="/Applications/Vulmet.app"
PREFIX_PATH="${HOME}/Library/Application Support/Vulmet/Prefixes/DailyApps"
OUT_DIR="/tmp/vulmet-steam-verify"
TIMEOUT_SEC=35
SETTLE_SEC=6

usage() {
  cat >&2 <<'EOF'
Usage: scripts/verify-steam-render.sh [options]
Options:
  --app <path>       Path to Vulmet.app (default: /Applications/Vulmet.app)
  --prefix <path>    Wine prefix containing Steam (default: ~/Library/Application Support/Vulmet/Prefixes/DailyApps)
  --out-dir <dir>    Directory for report & compressed screenshot (default: /tmp/vulmet-steam-verify)
  --timeout <sec>    Max seconds to wait for Steam window (default: 35)
  --settle <sec>     Seconds to wait after window appears for CEF paint (default: 6)
  -h, --help         Show help
EOF
  exit 2
}

while [ $# -gt 0 ]; do
  case "$1" in
    --app) APP_PATH="$2"; shift 2 ;;
    --prefix) PREFIX_PATH="$2"; shift 2 ;;
    --out-dir) OUT_DIR="$2"; shift 2 ;;
    --timeout) TIMEOUT_SEC="$2"; shift 2 ;;
    --settle) SETTLE_SEC="$2"; shift 2 ;;
    -h|--help) usage ;;
    *) echo "Unknown option: $1" >&2; usage ;;
  esac
done

mkdir -p "$OUT_DIR"
REPORT_FILE="$OUT_DIR/steam_render_report.txt"
RAW_PNG="$OUT_DIR/steam_after_raw.png"
COMP_JPG="$OUT_DIR/steam_after.jpg"
STEAM_LOGS="$PREFIX_PATH/drive_c/Program Files (x86)/Steam/logs"

if [ ! -d "$APP_PATH" ]; then
  echo "FAIL: App bundle not found at $APP_PATH" >&2
  exit 1
fi
if [ ! -d "$PREFIX_PATH" ]; then
  echo "FAIL: Wine prefix not found at $PREFIX_PATH" >&2
  exit 1
fi

find_wineserver() {
  for cand in \
    "$HOME/Library/Application Support/Vulmet/RuntimeCache"/*/runtime/bin/wineserver \
    "$HOME/Library/Application Support/Vulmet/Engines/winecx-rebased-runtime-v4.9.0/Libraries/Wine/bin/wineserver" \
    "$HOME/Library/Application Support/Vulmet/Engines"/*/Libraries/Wine/bin/wineserver; do
    if [ -x "$cand" ]; then
      echo "$cand"
      return 0
    fi
  done
  return 1
}

WINESERVER_BIN="$(find_wineserver || true)"
WINE_BIN=""
if [ -n "$WINESERVER_BIN" ]; then
  cand_wine="$(dirname "$WINESERVER_BIN")/wine"
  if [ -x "$cand_wine" ]; then
    WINE_BIN="$cand_wine"
  fi
fi
STEAM_EXE="$PREFIX_PATH/drive_c/Program Files (x86)/Steam/steam.exe"

query_best_steam_window() {
  swift -e '
import Cocoa
import CoreGraphics
let front = NSWorkspace.shared.frontmostApplication
let frontInfo = "\(front?.localizedName ?? "none")(\(front?.processIdentifier ?? 0))"
let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
var best: (Int, Int, String, Int, Int, Int)? = nil
for w in list {
    let owner = w[kCGWindowOwnerName as String] as? String ?? ""
    let name = w[kCGWindowName as String] as? String ?? ""
    let pid = w[kCGWindowOwnerPID as String] as? Int ?? 0
    let num = w[kCGWindowNumber as String] as? Int ?? 0
    let layer = w[kCGWindowLayer as String] as? Int ?? -1
    let b = w[kCGWindowBounds as String] as? [String: Any] ?? [:]
    let width = Int((b["Width"] as? Double) ?? 0)
    let height = Int((b["Height"] as? Double) ?? 0)
    if layer == 0 && owner.lowercased().contains("wine") && width >= 300 && height >= 200 {
        if name.lowercased().contains("debugger") || name.lowercased().contains("program error") {
            continue
        }
        let area = width * height
        if best == nil || area > best!.5 {
            best = (num, pid, name, width, height, area)
        }
    }
}
if let b = best {
    print("\(b.0)|\(b.1)|\(b.2)|\(b.3)x\(b.4)|\(frontInfo)")
}
' 2>/dev/null || true
}

eval_capture_png() {
  local raw_png="$1"
  local comp_jpg="$2"
  python3 - "$raw_png" "$comp_jpg" <<'PY'
import sys, json
from PIL import Image

raw_path, jpg_path = sys.argv[1], sys.argv[2]
img = Image.open(raw_path).convert('RGB')
w, h = img.size
img.save(jpg_path, format='JPEG', quality=82, optimize=True)

def stats(px_list):
    n = len(px_list)
    if n == 0:
        return {"pixels": 0, "mean_luma": 0.0, "non_black_gt10_pct": 0.0, "non_black_gt5_pct": 0.0, "luma_variance": 0.0, "rgb_variance": 0.0}
    lums = [0.299*r + 0.587*g + 0.114*b for (r,g,b) in px_list]
    mean_lum = sum(lums)/n
    nb10 = sum(1 for l in lums if l > 10.0) / n * 100.0
    nb5 = sum(1 for l in lums if l > 5.0) / n * 100.0
    var_lum = sum((l - mean_lum)**2 for l in lums) / n
    mr = sum(r for r,g,b in px_list)/n
    mg = sum(g for r,g,b in px_list)/n
    mb = sum(b for r,g,b in px_list)/n
    var_rgb = sum((r-mr)**2 + (g-mg)**2 + (b-mb)**2 for r,g,b in px_list) / (3*n)
    return {
        "pixels": n,
        "mean_luma": round(mean_lum, 3),
        "non_black_gt10_pct": round(nb10, 3),
        "non_black_gt5_pct": round(nb5, 3),
        "luma_variance": round(var_lum, 3),
        "rgb_variance": round(var_rgb, 3),
    }

crop_top = max(60, int(h * 0.12))
margin = 8
interior = img.crop((margin, crop_top, max(margin+1, w-margin), max(crop_top+1, h-margin)))
get_px = (lambda im: list(im.get_flattened_data())) if hasattr(img, "get_flattened_data") else (lambda im: list(im.getdata()))
full_s = stats(get_px(img))
int_s = stats(get_px(interior))
passed = (
    int_s["non_black_gt5_pct"] >= 50.0
    and int_s["mean_luma"] >= 8.0
    and int_s["rgb_variance"] >= 15.0
)
print(json.dumps({
    "size": f"{w}x{h}",
    "full": full_s,
    "interior": int_s,
    "passed": passed,
}))
PY
}

graceful_cleanup() {
  if [ -n "$WINESERVER_BIN" ] && [ -x "$WINESERVER_BIN" ]; then
    WINEPREFIX="$PREFIX_PATH" "$WINESERVER_BIN" -k >/dev/null 2>&1 || true
  fi
  osascript -e 'tell application "Vulmet" to quit' >/dev/null 2>&1 || true
  sleep 2
  pkill -TERM -f '/Applications/Vulmet\.app/Contents/MacOS/Vulmet' >/dev/null 2>&1 || true
  sleep 1
  pkill -KILL -f '/Applications/Vulmet\.app/Contents/MacOS/Vulmet' >/dev/null 2>&1 || true
  if [ -n "$WINESERVER_BIN" ] && [ -x "$WINESERVER_BIN" ]; then
    WINEPREFIX="$PREFIX_PATH" "$WINESERVER_BIN" -k >/dev/null 2>&1 || true
  fi
  sleep 1
}

echo "[verify-steam-render] Cleaning up any pre-existing Vulmet / DailyApps Steam processes..."
graceful_cleanup

# Truncate Steam CEF logs so we inspect only this fresh launch.
if [ -d "$STEAM_LOGS" ]; then
  : > "$STEAM_LOGS/cef_log.txt" 2>/dev/null || true
  : > "$STEAM_LOGS/webhelper.txt" 2>/dev/null || true
  : > "$STEAM_LOGS/webhelper_gpu.txt" 2>/dev/null || true
fi

echo "[verify-steam-render] Launching /Applications/Vulmet.app with VULMET_AUTOLAUNCH_STEAM=1..."
VULMET_AUTOLAUNCH_STEAM=1 open -n -a "$APP_PATH" --env VULMET_AUTOLAUNCH_STEAM=1

FOUND_WID=""
FOUND_PID=""
FOUND_NAME=""
FOUND_BOUNDS=""
FRONTMOST_AT_DETECT=""
ELAPSED=0

for i in $(seq 1 "$TIMEOUT_SEC"); do
  sleep 1
  ELAPSED="$i"
  MATCH="$(query_best_steam_window)"
  if [ -n "$MATCH" ]; then
    IFS='|' read -r FOUND_WID FOUND_PID FOUND_NAME FOUND_BOUNDS FRONTMOST_AT_DETECT <<< "$MATCH"
    WIN_W="${FOUND_BOUNDS%x*}"
    WIN_H="${FOUND_BOUNDS#*x}"
    if { [ "${WIN_W:-0}" -ge 700 ] && [ "${WIN_H:-0}" -ge 400 ]; } || [ "$i" -ge $((TIMEOUT_SEC - 5)) ]; then
      echo "[verify-steam-render] Steam window detected at t=${ELAPSED}s: WID=$FOUND_WID PID=$FOUND_PID NAME=[$FOUND_NAME] SIZE=$FOUND_BOUNDS FRONTMOST=$FRONTMOST_AT_DETECT"
      break
    fi
  fi
done

if [ -z "$FOUND_WID" ]; then
  echo "FAIL: Timed out after ${TIMEOUT_SEC}s waiting for Steam window." | tee "$REPORT_FILE"
  graceful_cleanup
  exit 1
fi

sleep "$SETTLE_SEC"

# Allow up to 12s for initial main-window CEF paint after login splash transitions to Steam main window.
PIXEL_PASSED="FAIL"
PIXEL_EVAL=""
for attempt in 1 2 3 4; do
  LATEST="$(query_best_steam_window)"
  if [ -n "$LATEST" ]; then
    IFS='|' read -r FOUND_WID FOUND_PID FOUND_NAME FOUND_BOUNDS FRONTMOST_AT_SETTLE <<< "$LATEST"
  else
    FRONTMOST_AT_SETTLE="$FRONTMOST_AT_DETECT"
  fi
  if screencapture -x -o -l "$FOUND_WID" "$RAW_PNG" 2>/dev/null && [ -s "$RAW_PNG" ]; then
    PIXEL_EVAL="$(eval_capture_png "$RAW_PNG" "$COMP_JPG")"
    PIXEL_PASSED=$(python3 -c 'import sys,json; print("PASS" if json.loads(sys.argv[1])["passed"] else "FAIL")' "$PIXEL_EVAL")
  fi
  if [ "$PIXEL_PASSED" = "PASS" ]; then
    break
  fi
  sleep 3
done

# Multi-tab & resize/refocus checks on logged-in Steam main window
MULTITAB_RESULTS=""
MULTITAB_GATE="PASS"
if [ -n "$WINE_BIN" ] && [ -f "$STEAM_EXE" ]; then
  run_step() {
    local step_name="$1"
    local uri="$2"
    local wait_s="${3:-5}"
    if [ -n "$uri" ]; then
      WINEPREFIX="$PREFIX_PATH" WINEDEBUG=-all "$WINE_BIN" "$STEAM_EXE" "$uri" >/dev/null 2>&1 || true
      sleep "$wait_s"
    fi
    local cur="$(query_best_steam_window)"
    if [ -n "$cur" ]; then
      IFS='|' read -r FOUND_WID FOUND_PID FOUND_NAME FOUND_BOUNDS _ <<< "$cur"
    fi
    local spng="$OUT_DIR/step_${step_name}.png"
    local sjpg="$OUT_DIR/step_${step_name}.jpg"
    screencapture -x -o -l "$FOUND_WID" "$spng"
    local seval="$(eval_capture_png "$spng" "$sjpg")"
    local spass=$(python3 -c 'import sys,json; print("PASS" if json.loads(sys.argv[1])["passed"] else "FAIL")' "$seval")
    MULTITAB_RESULTS="${MULTITAB_RESULTS}${step_name}=${spass} ${seval}\n"
    if [ "$spass" != "PASS" ]; then
      MULTITAB_GATE="FAIL"
    fi
  }
  run_step "library" "steam://open/games" 5
  run_step "store" "steam://store" 8
  run_step "community" "steam://url/CommunityHome" 6
  osascript -e "tell application \"System Events\" to set size of window 1 of (first process whose unix id is ${FOUND_PID}) to {1200, 760}" >/dev/null 2>&1 || true
  sleep 2
  run_step "resize" ""
  osascript -e 'tell application "Finder" to activate' >/dev/null 2>&1 || true
  sleep 1
  osascript -e "tell application \"System Events\" to set frontmost of (first process whose unix id is ${FOUND_PID}) to true" >/dev/null 2>&1 || true
  sleep 2
  run_step "refocus" ""
fi

# Check cef_log.txt & webhelper.txt for GPU crash loops
CEF_CRASHES=0
if [ -f "$STEAM_LOGS/cef_log.txt" ]; then
  CEF_CRASHES=$(grep -cE 'ResourceManager11|0x8876086A|GPU process exited unexpectedly|The GPU process has crashed' "$STEAM_LOGS/cef_log.txt" || true)
fi
WEBHELPER_GPU_DISABLE=0
if [ -f "$STEAM_LOGS/webhelper.txt" ]; then
  WEBHELPER_GPU_DISABLE=$(grep -cE 'Disabling GPU acceleration: Disabled/CrashCount|Triggering shutdown due to GPU process restarts' "$STEAM_LOGS/webhelper.txt" || true)
fi

CEF_LOG_EXCERPT=$(tail -n 30 "$STEAM_LOGS/cef_log.txt" 2>/dev/null || echo "(missing)")

# Verify user.reg invariants after launch (wait for graceful shutdown first so wineserver flushes user.reg)
if [ -n "$WINE_BIN" ] && [ -f "$STEAM_EXE" ]; then
  WINEPREFIX="$PREFIX_PATH" WINEDEBUG=-all "$WINE_BIN" "$STEAM_EXE" -shutdown >/dev/null 2>&1 || true
  sleep 4
fi
graceful_cleanup

REG_CHECK=$(python3 - "$PREFIX_PATH/user.reg" <<'PY'
import sys, re
text = open(sys.argv[1], errors='replace').read()
def read_sec(sec):
    m = re.search(r'\[' + re.escape(sec) + r'\][^\n]*\n(.*?)(?=\n\[|\Z)', text, re.S | re.I)
    if not m: return {}
    out = {}
    for line in m.group(1).splitlines():
        kv = re.match(r'^"([^"]+)"=(.+)$', line.strip())
        if kv:
            out[kv.group(1).lower()] = kv.group(2).strip().strip('"')
    return out
steam = read_sec(r'Software\\Valve\\Steam')
appdef = read_sec(r'Software\\Wine\\AppDefaults\\steamwebhelper.exe\\DllOverrides')
stale = [k for k in ('d3d10core', 'd3d11', 'dxgi') if appdef.get(k, '').lower() in ('builtin', 'b')]
g1 = steam.get('gpuaccelwebviews', '<unset>')
g3 = steam.get('gpuaccelwebviewsv3', '<unset>')
h264 = steam.get('h264hwaccel', '<unset>')
drift = (g1 != g3) or (len(stale) > 0)
print(f"GPUAccelWebViews={g1} GPUAccelWebViewsV3={g3} H264HWAccel={h264} STALE_BUILTIN={stale} REG_DRIFT={'YES' if drift else 'NO'}")
PY
)

RESIDUAL=$(ps aux | grep -iE '/Applications/Vulmet\.app|steam\.exe|steamwebhelper\.exe|wineserver' | grep -v grep | grep -v 'verify-steam-render' || true)
if [ -z "$RESIDUAL" ]; then
  RESIDUAL_STATUS="NONE"
else
  RESIDUAL_STATUS="$RESIDUAL"
fi

OVERALL="PASS"
if [ "$PIXEL_PASSED" != "PASS" ] || [ "$MULTITAB_GATE" != "PASS" ] || [ "$CEF_CRASHES" -gt 0 ] || [ "$WEBHELPER_GPU_DISABLE" -gt 0 ] || [ "$RESIDUAL_STATUS" != "NONE" ] || echo "$REG_CHECK" | grep -q "REG_DRIFT=YES"; then
  OVERALL="FAIL"
fi

{
  echo "=== VULMET STEAM RENDER VERIFICATION ==="
  echo "TIMESTAMP=$(date -Iseconds)"
  echo "APP_PATH=$APP_PATH"
  echo "PREFIX_PATH=$PREFIX_PATH"
  echo "WINDOW_DETECT_SEC=$ELAPSED"
  echo "WINDOW_INFO=WID:$FOUND_WID PID:$FOUND_PID NAME:[$FOUND_NAME] SIZE:$FOUND_BOUNDS"
  echo "FRONTMOST_AT_DETECT=$FRONTMOST_AT_DETECT"
  echo "FRONTMOST_AT_SETTLE=$FRONTMOST_AT_SETTLE"
  echo "PIXEL_STATS=$PIXEL_EVAL"
  echo "PIXEL_GATE=$PIXEL_PASSED"
  echo "MULTITAB_GATE=$MULTITAB_GATE"
  printf "%b" "$MULTITAB_RESULTS"
  echo "CEF_GPU_CRASH_COUNT=$CEF_CRASHES"
  echo "WEBHELPER_GPU_DISABLE_COUNT=$WEBHELPER_GPU_DISABLE"
  echo "REGISTRY_STATE=$REG_CHECK"
  echo "RESIDUAL_PROCESSES=$RESIDUAL_STATUS"
  echo "SCREENSHOT_RAW=$RAW_PNG"
  echo "SCREENSHOT_COMPRESSED=$COMP_JPG"
  echo "OVERALL_STATUS=$OVERALL"
  echo ""
  echo "=== CEF LOG EXCERPT ==="
  echo "$CEF_LOG_EXCERPT"
} | tee "$REPORT_FILE"

if [ "$OVERALL" != "PASS" ]; then
  exit 1
fi
