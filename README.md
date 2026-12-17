# Vulmet

English | [简体中文](README.zh-CN.md)

![macOS 14+](https://img.shields.io/badge/macOS-14%2B-000000?logo=apple&logoColor=white)
![Arch x86_64](https://img.shields.io/badge/Arch-x86__64-0071C5)
![Swift 5.9+](https://img.shields.io/badge/Swift-5.9%2B-F05138?logo=swift&logoColor=white)
[![License: GPL-3.0-only](https://img.shields.io/badge/License-GPL--3.0--only-blue.svg)](LICENSE)

Vulmet is a native SwiftUI Windows game and application launcher, Wine container manager, and graphics backend hub built for Intel `x86_64` Macs (`org.vulmet.app`).

Vulmet centers on **WineCX Rebased** (`WINEMSYNC=1` by default) and **dual native Mesa Vulkan backends**: **AMD AccelVK (`v0.2.3`)** for supported AMD RDNA GPUs and **NVIDIA NVK (`Beta`)** aligned with `HighDelay/nvidia-macos-driver-nvk` for NVIDIA GPUs on Intel macOS. `Vulmet.app` ships only open-source components and never bundles any third-party non-GPL or NVIDIA binaries.

> **Experimental Software**: Vulmet is under active development. NVIDIA NVK support is currently in **Beta**. Rough edges and compatibility or stability issues are expected; broad out-of-the-box support for every Windows title is not guaranteed.

## Highlights

- **Dual Native Mesa Vulkan Backends**:
  - **AMD AccelVK (`v0.2.3`, `WINEMSYNC=1` default)**: Pure user-space Vulkan 1.4 (`Mesa RADV + ACO` over `IOAccelerator`, zero `Metal.framework`) paired with bundled `vkd3d-proton-v3.2-vulmet.2` and upstream `DXVK`.
  - **NVIDIA NVK (`Beta`)**: Aligned with `HighDelay/nvidia-macos-driver-nvk` and `yaagl-nvk`, with dual-layer readiness detection (`/Library/GPUBundles/nvmtl/wine` + live IORegistry `NVAccel`/`NVRM`), optional SHA-256 verified standalone user-space `wine-nvk-provider-*.tar.gz` downloads, automatic cross-backend DLL/`NGXCore` cleanup, NVK native HUD, version-gated DLSS Super Resolution, and zero non-GPL binaries bundled inside `Vulmet.app`.
- **Built-in Open-Source Companion Stack**: Bundles **`MangoHud-macOS v0.1.3-macos`** (live hot-reload, default non-game process blacklist, small-swapchain filtering, NVIDIA `NVAccel` telemetry & unavailable-sensor guards), **`MacDrvInputShim v1.4.0`** (1x non-HiDPI anti-mis-doubling & live 1x/2x Retina/DPI synchronization, per-app independent HiDPI `RetinaMode`, windowed/borderless overflow clamping, relative mouse fixes), and **`AMDShim v1.0.1`** (open-source AGS/ADL2 shim).
- **Automatic Installed-Component Updates**: Silently checks upstream updates on launch (12-hour throttle, `ETag`/`304` zero-quota validation, and unified GitHub CDN mirror fallback) only for installed Wine engines (`WineCX Rebased`, `Gcenx Wine`), `AccelVK`, translation layers (`vkd3d-proton`, `DXVK`, `DXMT`), and installed/hardware-matched `NVIDIA NVK`, surfacing non-intrusive badges, dismissible/skippable reminders, and SHA-256-verified one-click updates.
- **Container & Display Ergonomics**: Linked `Retina + DPI` presets with host-HiDPI-gated `.auto` Steam UI scaling, GPU-adaptive layer ordering, multi-drive Steam scanning with decoupled cold-start lifecycle tracking and Steam IPC forwarding, dynamic `winecfg` UTF-8 localization, 4-domain macOS proxy sync, and `vulmet-cli` automation.
- **CJK & Desktop Software Support**: Zero-duplication `.ttc` CJK font pipeline with Visual Novel / Galgame overrides, native silent runtime installers, and Electron/Chromium software-rendering fallbacks.

## Graphics Backends

| Backend | Supported APIs | Underlying Pipeline | Best Fit | Key Characteristics |
|---|---|---|---|---|
| **AccelVK (RADV) `v0.2.3`** | Direct3D 9/10/11/12, Vulkan 1.4 | `DX9/10/11/12 -> DXVK / vkd3d-proton -> Mesa RADV -> IOAccelerator` | Default primary stack for AMD RDNA GPUs | Pure user-space Vulkan 1.4 with zero `Metal.framework`; default `WINEMSYNC=1`; ships bundled `vkd3d-proton-v3.2-vulmet.2` (`allow_fl_without_sparse`, `emulate_tiled_resources`), `AMDShim v1.0.1`, and `MangoHud-macOS v0.1.3-macos`. |
| **NVIDIA NVK (`Beta`)** | Direct3D 10/11/12, Vulkan | `DX10/11/12 -> NVK patched DXVK / vkd3d-proton -> Mesa NVK -> NVMTL` | NVIDIA GPUs with `HighDelay/nvidia-macos-driver-nvk` installed | Dual-layer readiness check (disk manifest + live IORegistry `NVAccel`/`NVRM`); CoW runtime aliasing preventing MoltenVK fallback; WOW64-safe `n,b` overrides; isolated NVK shader cache; automatic cross-backend cleanup; NVK native HUD (`WINE_NVK_HUD`); version-gated DLSS Super Resolution; independent `MacDrvInputShim` toggle; skips `AMDShim` and `MangoHud-macOS`. |
| **DXVK (DXVK-macOS)** | Direct3D 10/11 | `DX10/11 -> DXVK-macOS -> MoltenVK -> Metal` | DX10/11 fallback & Steam web UI isolation | Disables MoltenVK Argument Buffers to improve `steamwebhelper.exe` rendering stability. |
| **DXMT** | Direct3D 10/11 | `DX10/11 -> DXMT -> Native Metal` | Experimental DX10/11 testing on Metal 3 Macs | Translates Direct3D 10/11 directly to Metal without MoltenVK. |
| **WineD3D** | Direct3D 9/10/11, OpenGL | Wine built-in `WineD3D` | 2D desktop apps, Visual Novels, Electron/Chromium | Lightweight fallback; automatically pairs with software rendering for Electron/Chromium apps when needed. |
| **D3DMetal-x86** *(Frozen Legacy)* | Direct3D 10/11/12, DXGI | `DX10/11/12 -> D3DMetal-x86 -> Metal 3` | Historical read-only compatibility | Permanently frozen external runtime; discovered read-only when already present and never required for AccelVK or NVIDIA NVK. |

## Built-in Open-Source Companion Components

| Component | Version | License | Role & Isolation |
|---|---|---|---|
| **MangoHud-macOS** | `v0.1.3-macos` | `MIT` | Real-time hot-reloading Vulkan HUD on AccelVK with live host-telemetry preview, default non-game process blacklist, small-swapchain filtering, NVIDIA `NVAccel` telemetry & missing-metric guards, zero `Metal.framework` linkage, and `RTLD_NOW` isolation (automatically skipped by default on NVIDIA NVK, which uses `WINE_NVK_HUD`). |
| **MacDrvInputShim** | `v1.4.0` | `LGPL-2.1-or-later` | 1x non-HiDPI anti-mis-doubling, dynamic 1x/2x Retina & 96-DPI fallback sync, per-app independent HiDPI `RetinaMode`, logical windowed/borderless frame clamping to prevent screen overflow, and pinned/relative mouse cursor fixes (independently toggleable under NVIDIA NVK for troubleshooting). |
| **AMDShim** | `v1.0.1` | `LGPL-2.1-or-later` | Open-source `amd_ags_x64.dll` and `atiadlxx.dll` / `atiadlxy.dll` shims for AMD AccelVK containers (strictly blocked from NVIDIA NVK containers). |
| **vkd3d-proton (patched)** | `v3.2-vulmet.2` | `LGPL-2.1-or-later` | Bundled DX12-to-Vulkan layer for AccelVK with `allow_fl_without_sparse` and `emulate_tiled_resources` support. |

## Key Features

| Area | Capabilities |
|---|---|
| **Import & Library** | Drag-and-drop `.exe`/`.msi`/`.bat`/`.cmd` or Finder "Open With -> Vulmet" for `.exe`; zero-copy portable folder linking; PE icon extraction and DLL dependency scanning; favorites, playtime tracking, custom covers, launch presets, save backups, menu bar quick controls, and in-app GitHub Releases updater. |
| **Steam Integration & Lifecycle** | Universal multi-drive Steam scanner reading `libraryfolders.vdf` and mounted `dosdevices/` in any container; equal Home library registration; CEF black-screen mitigation, Steam IPC forwarding when a Steam host is already running, and decoupled cold-start tracking so stopping a game never terminates Steam. |
| **Containers, Display & Proxy** | Strict Wine prefix isolation with reversible per-backend DLL deployment and automatic cross-backend cleanup; linked `Retina + DPI` presets and per-app HiDPI separation; dynamic `winecfg` UTF-8 localization; external prefix mounting, `.tar.gz` archive backup/restore, and live process monitor; 4-domain macOS system proxy sync (`localhost` bypass, Steam CDN bypass by default, per-app overrides); idempotent Display Class GPU driver metadata sync. |
| **CJK Fonts & Visual Novels** | Multi-weight Source Han and LXGW CJK font catalogs packaged as zero-duplication `.ttc` aliases with automatic Windows family mapping and conflict quarantine; dedicated Visual Novel / Galgame font replacement overrides; native silent runtime installers alongside a bundled Winetricks catalog browser. |
| **Engines, Layers & Diagnostics** | SHA-256 verified Wine engine catalog (WineCX Rebased, WineCX, Gcenx Staging/Devel/Wine 12 RC, plus non-destructive migration prompts for historical CrossOver entries); GPU-adaptive Graphics Layer view placing NVIDIA NVK first on pure NVIDIA hosts and AccelVK first on AMD/default hosts; isolated AccelVK and NVK shader caches; structured `[Vulmet NVK Preflight]` diagnostics and built-in Win64 graphics/audio probe (`vulmet-probe.exe`). |

## Requirements

| Category | Requirement |
|---|---|
| **Operating System** | macOS 14.0+ (minimum); verified on macOS 26.x |
| **Architecture** | Intel `x86_64` |
| **GPU** | AMD RDNA2/RDNA1 recommended for `AccelVK (RADV) v0.2.3` (hardware-verified on Radeon RX 6750 GRE 12GB); NVIDIA GPU with system-installed `HighDelay/nvidia-macos-driver-nvk` driver for `NVIDIA NVK (Beta)`; Metal 3-capable GPU for `DXVK-macOS` / `DXMT`; any macOS-supported GPU for `WineD3D` |
| **Build Toolchain** | Xcode Command Line Tools (`DEVELOPER_DIR=/Library/Developer/CommandLineTools`) and Swift 5.9+ on standard Apple CLT paths (`/usr/bin:/bin:/usr/sbin:/sbin`) |
| **App & Data Paths** | Bundle ID `org.vulmet.app`; single installed app `/Applications/Vulmet.app`; default data directory `~/Library/Application Support/Vulmet/` (override via `VULMET_DATA_DIR`), caches in `~/Library/Caches/Vulmet/`, logs in `~/Library/Logs/Vulmet/` |

## Build & Package

Always build with standard Apple Command Line Tools on `PATH` so MinGW/Wine toolchains do not interfere with native macOS compilation.

### Common Commands

```sh
# Run the SwiftPM unit test suite
PATH="/usr/bin:/bin:/usr/sbin:/sbin" swift test

# Build and install /Applications/Vulmet.app
# (automatically cleans up dist/Vulmet.app and refreshes LaunchServices)
DEVELOPER_DIR=/Library/Developer/CommandLineTools PATH="/usr/bin:/bin:/usr/sbin:/sbin" \
  ./scripts/build-app.sh --install
```

To set an explicit version tag for `.app` metadata and `.zip` output, prepend `RELEASE_VERSION=v0.5.4`.

### Performance HUD (MangoHud-macOS, NVK Native HUD & Metal HUD)

Vulmet bundles the x86_64 **`MangoHud-macOS v0.1.3-macos`** Vulkan layer at app-build time; the compiled dylib is not committed to this repository. By default, `scripts/build-app.sh` reads `../MangoHud-macOS/dist/MangoHud-macos-layer/explicit_layer.d/`. Override with `MANGOHUD_LAYER_DIR` and `MANGOHUD_LICENSE` when packaging from a custom location.

On **AccelVK**, Settings > Performance HUD lets you toggle **Show in Game** live and edit presets, layout, position, font size, opacity, rounding, and metrics while games are running (atomically updating `MangoHud.conf` for instant hot-reload without restarting), alongside a live preview driven by host hardware telemetry. Non-game helper processes are excluded by default, and small swapchains are filtered out. `vulmet-cli hud status --json` inspects active HUD components, and launches accept `--hud-backend off|mangohud|mesa` and `--hud-preset minimal|horizontal|detailed|custom`.

On **NVIDIA NVK (Beta)**, `MangoHud-macOS` is automatically skipped to avoid AMD telemetry or Vulkan layer conflicts; use the built-in **NVK Native HUD** toggle (`WINE_NVK_HUD` / `NVK_HUD`, or `--nvk-hud` / `--no-nvk-hud` in `vulmet-cli`) instead.

On **Metal-presented fallback backends** (**`D3DMetal-x86`**, **`DXMT`**, **`DXVK-macOS`**, and **`WineD3D`**), Vulmet uniformly supports macOS's native **Metal Performance HUD** (`MTL_HUD_ENABLED=1`) at both the container and per-app levels (as well as `--metal-hud` / `--no-metal-hud` in `vulmet-cli`), while strictly stripping `MTL_HUD_ENABLED` on `AccelVK` and `NVIDIA NVK` and preventing `MangoHud-macOS` or `WINE_NVK_HUD` leakage.

### CLI Control & Automation Debugging

`Vulmet.app` ships a signed headless CLI controller at `/Applications/Vulmet.app/Contents/MacOS/vulmet-cli` alongside GUI automation hooks:

- **Workspace & Library**: `vulmet-cli version [--json]`, `vulmet-cli status [--json]`, `vulmet-cli doctor [--json]`, `vulmet-cli library list [--json]`, `vulmet-cli library show <query> [--json]`
- **Container & Runtime Control**: `vulmet-cli prefix list|ps|kill|sync-gpu <prefix>`, `vulmet-cli runtime prepare [--accelvk-dir <dir>] [--dll-overlay-dir <dir>]`, `vulmet-cli env <query-or-prefix> [flags] [--format shell|json]`
- **Headless Launch & Backend Controls**: `vulmet-cli launch <query> [options]` and `vulmet-cli exec --prefix <name-or-path> --exe <path> [options] [-- args...]` supporting `--backend <accelvk|nvidia-nvk|...>`, `--nvk-dir <dir>`, `--nvk-hud` / `--no-nvk-hud`, `--nvk-dlss` / `--no-nvk-dlss`, `--no-macdrv-input-shim`, `--metal-hud` / `--no-metal-hud`, `--log-dir`, `--frame-prof`, `--perf-stats`, `--wsi-stats`, `--info-log`, `--wsi-dump-dir`, `--wsi-dump-trigger`, `--dll-overlay-dir`, `--virtual-gamepad <off|all|xinput13|xinput14>`, `--ensure-steam-host`, `--telemetry-csv`, `--circuit-breaker`, and `--timeout`
- **Virtual Gamepad Automation**: `vulmet-cli gamepad status|reset|press|hold|stick` (using bundled `"Wine builtin DLL"`-stamped `xinput1_3`/`xinput1_4`/`xinput9_1_0` DLLs from `scripts/virtual-gamepad/`, zero game-folder invasion; see [docs/AUTOMATION_DEBUGGING.md](docs/AUTOMATION_DEBUGGING.md))
- **GPU Telemetry, Frame Capture & Cache**: `vulmet-cli telemetry [--interval <s>] [--count <n>] [--csv <path>] [--circuit-breaker] [--json]`, `vulmet-cli capture --dump-dir <dir> --trigger <path> --out <png> [--10bit]`, `vulmet-cli cache inspect|prune-corrupt [--since <epoch>] [--until <epoch>] [--dry-run] [--json]`
- **GUI Automation Env Vars**: `VULMET_AUTOLAUNCH_TARGET=<uuid|appID|title|steam>`, `VULMET_SESSION_LOG_FILE=<path>` / `VULMET_SESSION_LOG_DIR=<dir>`, `VULMET_LAUNCH_EXTRA_ARGS="<args>"`, `VULMET_AUTO_QUIT_ON_EXIT=1`

### `scripts/build-app.sh` Options

| Option / Env Var | Description |
|---|---|
| `--install` | Install the signed `Vulmet.app` to `/Applications` (or `--install-dir`), remove `dist/Vulmet.app`, and refresh LaunchServices to prevent duplicate app entries. |
| `--install-dir <dir>` | Target directory used with `--install` (default: `/Applications`). |
| `--out-dir <dir>` | Output directory for build artifacts and release `.zip` / `.sha256` archives (default: `./dist`). |
| `--candidate <label>` | Build a side-by-side candidate bundle (`Vulmet (<label>).app`) with an isolated candidate Bundle ID. |
| `--keep-dist-app` | Retain `dist/Vulmet.app` after `--install` instead of removing it. |
| `RELEASE_VERSION=<tag>` | Set the explicit version tag for `Info.plist` metadata and release `.zip` / `.sha256` naming (for example `RELEASE_VERSION=v0.5.4`). |
| `MANGOHUD_LAYER_DIR` / `MANGOHUD_LICENSE` | Point to a custom `MangoHud-macOS` `explicit_layer.d` directory and matching MIT license file. |

## Ecosystem & Licensing

| Repository | Role | License |
|---|---|---|
| **[Tesget512/Vulmet](https://github.com/Tesget512/Vulmet)** *(this repo)* | Native macOS SwiftUI launcher, Wine container manager, and graphics backend hub | [GPL-3.0-only](LICENSE) |
| **[Tesget512/AccelVK](https://github.com/Tesget512/AccelVK)** | Pure user-space Vulkan 1.4 driver for AMD RDNA (`Mesa RADV + ACO` over `IOAccelerator`, zero `Metal.framework`) | `GPL-3.0-only` |
| **[Tesget512/MangoHud-macOS](https://github.com/Tesget512/MangoHud-macOS)** | macOS Vulkan performance HUD layer bundled at build time (`v0.1.3-macos`) | `MIT` |
| **[HighDelay/nvidia-macos-driver-nvk](https://github.com/HighDelay/nvidia-macos-driver-nvk)** *(external)* | External user-installed macOS NVIDIA NVK driver & Wine provider (detected at runtime, **never bundled** in `Vulmet.app`) | `PolyForm Noncommercial` |

**Distribution & Licensing Note**: `Vulmet` is licensed under `GPL-3.0-only`. Official `Vulmet.app` releases bundle only open-source companion components (`MangoHud-macOS` under `MIT`, plus `MacDrvInputShim`, `AMDShim`, and patched `vkd3d-proton` under `LGPL-2.1-or-later`). No third-party non-GPL, proprietary, or NVIDIA NVK binaries are embedded in `Vulmet.app`.
