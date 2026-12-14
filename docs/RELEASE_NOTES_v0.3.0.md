# Vulmet v0.3.0 (Draft)

## Highlights

### 1. First-Class Headless CLI Controller (`vulmet-cli`)
`/Applications/Vulmet.app/Contents/MacOS/vulmet-cli` is now built, ad-hoc signed, and bundled alongside `Vulmet.app` (using a case-insensitive-APFS-safe binary name distinct from `Vulmet`), sharing the same `VulmetKit` runtime, environment, registry, and process-tracking core:
- **Status & Library**: `vulmet-cli version`, `vulmet-cli status`, `vulmet-cli doctor`, `vulmet-cli library list`, `vulmet-cli library show <query>` (with `--json` structured output).
- **Container & Runtime Management**: `vulmet-cli prefix list|ps|kill|sync-gpu`, `vulmet-cli runtime prepare [--accelvk-dir <dir>] [--dll-overlay-dir <dir>]`, and `vulmet-cli env <query-or-prefix> [--format shell|json]`.
- **Automated Launch & Profiling**: `vulmet-cli launch <query>` and `vulmet-cli exec --prefix <name-or-path> --exe <path>` with unified `--log-dir` capture (`stdout.log`, `stderr.log`, `frame_prof.log`, `gpu_telemetry.csv`, `session.json`), `--perf-stats`, `--wsi-stats`, `--info-log`, `--wsi-dump-*`, `--radv-debug`, `--vkd3d-debug`, `--winedebug`, `--disable-rt`, `--sw-rt`, `--dll-overlay-dir`, `--ensure-steam-host`, `--circuit-breaker` (Single-Strike on `recoveryCount` / `.gpuRestart`), and `--timeout`.
- **Hardware Telemetry, WSI Frame Capture & Cache Maintenance**:
  - `vulmet-cli telemetry`: live IOKit `IOAccelerator` `PerformanceStatistics` + `.gpuRestart` sampler (JSON / CSV / circuit-breaker exit code `3`).
  - `vulmet-cli capture`: lossless full-resolution PNG capture directly from AccelVK `WSI_DUMP` (supports 8-bit BGRA and 10-bit `A2R10G10B10` swapchains without requiring macOS Screen Recording TCC permission).
  - `vulmet-cli cache inspect|prune-corrupt`: inspect and clean zero-byte or fault-window corrupted Mesa / vkd3d-proton shader cache entries (`--dry-run` supported).

### 2. GUI Automation Debug Hooks (`Vulmet.app`)
- Added `VULMET_AUTOLAUNCH_TARGET=<uuid|appID|title|steam>` and fixed `VULMET_AUTOLAUNCH_STEAM=1` so targeting `"steam"` selects the generic Steam client instead of accidentally launching the first Steam game entry in `library.json`.
- Added `VULMET_SESSION_LOG_FILE` / `VULMET_SESSION_LOG_DIR` via `SessionLogTeeWriter` so raw stdout/stderr (including `ACCELVK_PERF_STATS` and `ACCELVK_WSI_STATS`) are flushed directly to disk without `LogNoiseFilter` suppression or memory-only buffering.
- Added `VULMET_LAUNCH_EXTRA_ARGS` and `VULMET_AUTO_QUIT_ON_EXIT=1` for deterministic scripted GUI sessions.

### 3. Build & Packaging
- Updated `scripts/build-app.sh` to compile, bundle, inside-out sign, and verify `/Applications/Vulmet.app/Contents/MacOS/vulmet-cli` (including an APFS case-insensitive inode distinctness check) together with `/Applications/Vulmet.app`.
- Bumped version metadata and HTTP `User-Agent` headers to `0.3.0`.
