# Vulmet

English | [简体中文](README.zh-CN.md)

![macOS 14+](https://img.shields.io/badge/macOS-14%2B-000000?logo=apple&logoColor=white)
![Arch x86_64](https://img.shields.io/badge/Arch-x86__64-0071C5)
![Swift 5.9+](https://img.shields.io/badge/Swift-5.9%2B-F05138?logo=swift&logoColor=white)
[![License: GPL-3.0-only](https://img.shields.io/badge/License-GPL--3.0--only-blue.svg)](LICENSE)

Vulmet is a native SwiftUI Windows game and application launcher, container manager, and graphics backend hub built for Intel `x86_64` Macs. It unifies open-source Wine engines, isolated prefixes, and multiple Direct3D/Vulkan translation layers behind a single macOS-native interface (`org.vulmet.app`).

Vulmet's default primary runtime stack is **WineCX Rebased** + **AccelVK (RADV)** (paired with bundled `vkd3d-proton` and upstream `DXVK`). `GPTK_For_x86` / `D3DMetal-x86` is fully decoupled as an optional external runtime that can be discovered at runtime or bundled via `--d3dmetal-dir`.

> **Experimental Software**: Vulmet is in early active development. Rough edges, incomplete workflows, and compatibility or stability issues are expected; broad out-of-the-box game or application support is not guaranteed.

## Highlights

- **Default Primary Stack (`WineCX Rebased` + `AccelVK (RADV)`)**: Ships out of the box with `WineCX Rebased` + `AccelVK (RADV)` + bundled `vkd3d-proton-v3.2-vulmet.2` + upstream `DXVK`, while `GPTK_For_x86` / `D3DMetal-x86` remains completely decoupled as an optional external runtime alongside `WineD3D`, `DXVK-macOS`, and `DXMT`.
- **Native macOS UX**: Built in SwiftUI with bilingual (English / Simplified Chinese) UI, Finder "Open With -> Vulmet" support (`.exe`, `.msi`, `.bat`, `.cmd`), menu bar controls, and a configurable performance HUD.
- **Steam & Prefix Management**: Multi-drive Steam library scanning, decoupled cold-start game lifecycle tracking, strict Wine prefix isolation, and macOS system proxy sync.
- **CJK & Desktop Software Support**: Zero-duplication CJK font pipeline with Visual Novel / Galgame overrides, silent runtime installers, and Electron/Chromium compatibility fallbacks.

## Graphics Backends

| Backend | Supported APIs | Underlying Pipeline | Best Fit | Key Characteristics |
|---|---|---|---|---|
| **AccelVK (RADV)** | Direct3D 10/11/12, Vulkan 1.4 | `DX10/11/12 -> vkd3d-proton / DXVK -> Mesa RADV -> IOAccelerator` | 3D & DX12 titles on supported AMD RDNA GPUs | Zero `Metal.framework` Vulkan 1.4 driver; ships bundled `vkd3d-proton-v3.2-vulmet.2` with Tiled/Reserved Resources emulation (`emulate_tiled_resources`) and `allow_fl_without_sparse`. |
| **D3DMetal-x86** *(Optional External Runtime)* | Direct3D 10/11/12, DXGI | `DX10/11/12 -> D3DMetal-x86 -> Metal 3` | Optional / Experimental: Metal 3-capable Intel Macs | Decoupled from Vulmet core (`GPTK_For_x86` / `D3DMetal-x86`); not required for the default `WineCX Rebased` + `AccelVK (RADV)` stack. Supports optional runtime discovery or all-in-one `.app` bundling via `--d3dmetal-dir`. |
| **DXVK (DXVK-macOS)** | Direct3D 10/11 | `DX10/11 -> DXVK-macOS -> MoltenVK -> Metal` | DirectX 10/11 titles & Steam web UI isolation | Automatically disables MoltenVK Argument Buffers to improve `steamwebhelper.exe` rendering stability. |
| **DXMT** | Direct3D 10/11 | `DX10/11 -> DXMT -> Native Metal` | Experimental DX10/11 testing on Intel Macs | Translates Direct3D 10/11 directly to Metal without MoltenVK. |
| **WineD3D** | Direct3D 9/10/11, OpenGL | Wine built-in `WineD3D` | 2D desktop apps, Visual Novels, Electron/Chromium | Lightweight fallback; automatically pairs with software-rendering fallback for Electron/Chromium apps when needed. |

## Key Features

| Area | Capabilities |
|---|---|
| **Import & Library** | Drag-and-drop or Finder "Open With -> Vulmet" for `.exe`/`.msi` installers; zero-copy portable folder linking; PE icon extraction and DLL dependency scanning; favorites, playtime tracking, custom covers, launch presets, save backups, menu bar quick controls, and performance HUD. |
| **Steam & Lifecycle** | Universal multi-drive Steam game scanner reading `libraryfolders.vdf` and mounted `dosdevices/` in any container; equal Home library registration; CEF black-screen mitigation and decoupled cold-start game tracking bound to live prefix processes so stopping a game never terminates Steam. |
| **Containers, Proxy & GPU Metadata** | Strict Wine prefix isolation with container-slot engine inheritance, external prefix mounting, `.tar.gz` archive backup/restore, Retina & DPI scaling, and live process monitor; automatic macOS system proxy sync across environment variables, `ALL_PROXY`, WinHTTP, and `DefaultConnectionSettings`; idempotent Display Class GPU driver metadata sync after cold wineserver boot. |
| **CJK Fonts & Visual Novels** | Multi-weight Source Han and LXGW CJK font catalogs packaged as zero-duplication `.ttc` aliases with automatic Windows family mapping and conflict quarantine; dedicated Visual Novel / Galgame font replacement overrides; native silent runtime installers alongside a bundled Winetricks catalog browser. |
| **Engines, Layers & Diagnostics** | SHA-256 verified Wine engine catalog (WineCX, WineCX Rebased, Gcenx Staging/Devel/Wine 12 RC, plus read-only CrossOver bottle support); managed downloads and auto-sync for AccelVK, `vkd3d-proton`, DXVK, DXMT, and D3DMetal-x86; unified shader cache management and built-in Win64 graphics/audio diagnostics (`vulmet-probe.exe`). |

## Requirements

| Category | Requirement |
|---|---|
| **Operating System** | macOS 14.0+ (minimum); verified on macOS 26.x |
| **Architecture** | Intel `x86_64` |
| **GPU** | AMD RDNA2/RDNA1 recommended for `AccelVK (RADV)` (hardware-verified on Radeon RX 6750 GRE 12GB); Metal 3-capable AMD or Intel GPU for `D3DMetal-x86`, `DXVK`, and `DXMT`; any macOS-supported GPU for `WineD3D` |
| **Build Toolchain** | Xcode Command Line Tools (`DEVELOPER_DIR=/Library/Developer/CommandLineTools`) and Swift 5.9+ on standard Apple CLT paths (`/usr/bin:/bin:/usr/sbin:/sbin`) |
| **App & Data Paths** | Bundle ID `org.vulmet.app`; installed app `/Applications/Vulmet.app`; default data directory `~/Library/Application Support/Vulmet/` (caches in `~/Library/Caches/Vulmet/`, logs in `~/Library/Logs/Vulmet/`) |

## Build & Package

Always build with standard Apple Command Line Tools on `PATH` so MinGW/Wine toolchains do not interfere with native macOS compilation.

### Common Commands

```sh
# Run the test suite
swift test

# Build and install UI-only Vulmet.app to /Applications
# (automatically cleans up dist/Vulmet.app and deduplicates LaunchServices)
DEVELOPER_DIR=/Library/Developer/CommandLineTools PATH="/usr/bin:/bin:/usr/sbin:/sbin" \
  ./scripts/build-app.sh --install

# Build and install an all-in-one Vulmet.app bundling D3DMetal-x86
DEVELOPER_DIR=/Library/Developer/CommandLineTools PATH="/usr/bin:/bin:/usr/sbin:/sbin" \
  ./scripts/build-app.sh --d3dmetal-dir /path/to/D3DMetal-x86-macos-x86_64 --install
```

To set an explicit version tag for `.app` metadata and `.zip` output, prepend `RELEASE_VERSION=v0.4.3`.

### MangoHud Vulkan HUD

Vulmet bundles the optional x86_64 MangoHud layer at app-build time; the upstream dylib is not stored in this repository. By default, `scripts/build-app.sh` reads `../MangoHud-macOS/dist/MangoHud-macos-layer/explicit_layer.d/`. Set `MANGOHUD_LAYER_DIR` to another trusted package or `explicit_layer.d` folder and `MANGOHUD_LICENSE` to its license notice when building.

The Settings > Performance HUD panel lets you toggle **Show in Game** live and edit MangoHud presets, layout, position, font size, opacity, rounding, and metrics while AccelVK games are running (changes atomically update the managed `MangoHud.conf` and hot-reload in game without restarting), alongside a live-simulated preview driven by real macOS host hardware telemetry. MangoHud styles are shared between the app and the CLI. `vulmet-cli hud status --json` reports whether the bundled or user override component is active. Launches accept `--hud-backend off|mangohud|mesa` and `--hud-preset minimal|horizontal|detailed|custom`; legacy `--hud` flags remain available for Mesa Overlay. User overrides live under `~/Library/Application Support/Vulmet/Layers/MangoHud/override/explicit_layer.d/` and can be restored from the advanced component section.

Only metrics exposed by the macOS MangoHud collector are offered. Hardware-dependent values may remain hidden when the active device does not report them.

### CLI Control & Automation Debugging

`Vulmet.app` ships a signed headless CLI controller at `/Applications/Vulmet.app/Contents/MacOS/vulmet-cli` alongside GUI automation environment hooks:

- **Workspace & Library**: `vulmet-cli version [--json]`, `vulmet-cli status [--json]`, `vulmet-cli doctor [--json]`, `vulmet-cli library list [--json]`, `vulmet-cli library show <query> [--json]`
- **Container & Runtime Control**: `vulmet-cli prefix list|ps|kill|sync-gpu <prefix>`, `vulmet-cli runtime prepare [--accelvk-dir <dir>] [--dll-overlay-dir <dir>]`, `vulmet-cli env <query-or-prefix> [flags] [--format shell|json]`
- **Headless Launch & Profiling**: `vulmet-cli launch <query> [options]` and `vulmet-cli exec --prefix <name-or-path> --exe <path> [options] [-- args...]` supporting `--log-dir`, `--frame-prof`, `--perf-stats`, `--wsi-stats`, `--info-log`, `--wsi-dump-dir`, `--wsi-dump-trigger`, `--dll-overlay-dir`, `--virtual-gamepad <off|all|xinput13|xinput14>`, `--ensure-steam-host`, `--telemetry-csv`, `--circuit-breaker`, and `--timeout`
- **Virtual Gamepad Automation**: `vulmet-cli gamepad status|reset|press|hold|stick` (using bundled `"Wine builtin DLL"`-stamped `xinput1_3`/`xinput1_4`/`xinput9_1_0` DLLs from `scripts/virtual-gamepad/`, zero game-folder invasion; see [docs/AUTOMATION_DEBUGGING.md](docs/AUTOMATION_DEBUGGING.md))
- **GPU Telemetry, Frame Capture & Cache**: `vulmet-cli telemetry [--interval <s>] [--count <n>] [--csv <path>] [--circuit-breaker] [--json]`, `vulmet-cli capture --dump-dir <dir> --trigger <path> --out <png> [--10bit]`, `vulmet-cli cache inspect|prune-corrupt [--since <epoch>] [--until <epoch>] [--dry-run] [--json]`
- **GUI Automation Env Vars**: `VULMET_AUTOLAUNCH_TARGET=<uuid|appID|title|steam>`, `VULMET_SESSION_LOG_FILE=<path>` / `VULMET_SESSION_LOG_DIR=<dir>`, `VULMET_LAUNCH_EXTRA_ARGS="<args>"`, `VULMET_AUTO_QUIT_ON_EXIT=1`

### `scripts/build-app.sh` Options

| Option | Description |
|---|---|
| `--install` | Install the signed `Vulmet.app` to `/Applications` (or `--install-dir`), remove `dist/Vulmet.app`, and refresh LaunchServices to avoid duplicate entries. |
| `--install-dir <dir>` | Target directory used with `--install` (default: `/Applications`). |
| `--d3dmetal-dir <dir>` | Embed an extracted `D3DMetal-x86` release directory (`bin/`, `lib/`, `share/`) directly into `Vulmet.app/Contents/Resources/`. |
| `--runtime-dir <dir>` / `--cli-dir <dir>` | Explicitly specify custom `D3DMetal-x86` runtime or `gptk-x86` CLI directories instead of auto-detecting from `--d3dmetal-dir`. |
| `--out-dir <dir>` | Output directory for build artifacts and release `.zip` / `.sha256` archives (default: `./dist`). |
| `--candidate <label>` | Build a side-by-side candidate bundle (`Vulmet (<label>).app`) with an isolated candidate Bundle ID. |
| `--keep-dist-app` | Retain `dist/Vulmet.app` after `--install` instead of removing it. |

> **Compatibility notes**: You can override the default support directory via `VULMET_DATA_DIR` (legacy `PORT86_DATA_DIR` is still accepted as a read-only fallback). Historical `port86.*` preferences and `Port86Apps` / `v3.2-port86.2` prefix artifacts remain recognized for smooth upgrades.

## Ecosystem & Licensing

| Repository | Role | License |
|---|---|---|
| **[Tesget512/Vulmet](https://github.com/Tesget512/Vulmet)** *(this repo)* | Native macOS SwiftUI launcher, container manager, and graphics backend hub | [GPL-3.0-only](LICENSE) |
| **[Tesget512/AccelVK](https://github.com/Tesget512/AccelVK)** | Pure user-space Vulkan 1.4 driver (Mesa RADV + ACO over `IOAccelerator`, zero `Metal.framework`) | `GPL-3.0-only` |
| **[Tesget512/GPTK_For_x86](https://github.com/Tesget512/GPTK_For_x86)** | `gptk-x86` CLI, runtime loader, diagnostic doctor, and test harness | `GPL-3.0` |
| **[Tesget512/mullion](https://github.com/Tesget512/mullion)** *(branch `x86-d3dmetal`)* | `D3DMetal-x86` Direct3D 10/11/12-to-Metal 3 translation engine | `LGPL-2.1-or-later` |

**Bundled Distribution Note**: `Vulmet` itself is licensed under `GPL-3.0-only`. All-in-one `Vulmet.app` packages built with `--d3dmetal-dir` also redistribute `GPL-3.0` (`gptk-x86`, `gptk-x86-doctor`) and `LGPL-2.1-or-later` (`D3DMetal-x86`) components, and remain subject to their respective corresponding-source obligations.
