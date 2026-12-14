# Vulmet v0.3.0

## Highlights

### 1. Universal Capability-Driven AMD FSR 4.1.2 Upscaling Stack (All Mesa RADV GPUs)
- **Zero `device_id` Hardcoding**: Added `CVulkanProbe` + `VulkanFSR4CapabilityProbe` (`vulmet-cli probe-fsr4 --json`) classifying any AMD RADV GPU strictly by live Vulkan extensions/features (`VK_KHR_fragment_shading_rate`, `VK_KHR_shader_integer_dot_product` 4×8-bit DP4A, `VK_KHR_shader_float16_int8`, `VK_KHR_cooperative_matrix`, `VK_EXT_shader_float8`, `minSubgroupSize`):
  - **Tier 4 (`fp8` + MLFG)** — RDNA 4 / GFX12+
  - **Tier 3 (`int8` / `int8_lite`)** — RDNA 3 / GFX11+
  - **Tier 2 (`int8_rdna2`, native FSR 3.1 FG retained)** — RDNA 2 / GFX10.3+
  - **Tier 0 (Unsupported -> Safe Auto-Fallback)** — RDNA 1 / Vega / Polaris / non-AMD GPUs never inject FSR 4 or OptiScaler by default and fall back cleanly to native upscaling with zero crash.
- **Open-Source LGPL-2.1 `amdxc64.dll` Shim**: Reproducible `llvm-mingw` build (`scripts/fsr4-amdxc64/`) with module-scoped `D3DKMTQueryAdapterInfo` IAT hook (zero WineCX `win32u.so` modifications).
- **RDNA 2 Native `4.1.2` Provider Alignment**: Prioritizes official GPUOpen FFX SDK `v2.4.0` (`amd_fidelityfx_upscaler_dx12.dll` with `FSR4-i8-2` / `ffxProvider_FSR4_Int8_Navi2`) on RDNA 2 rather than falling back to older `4.1.1` `amdxcffx64.dll` (`FSR4-i8`), while always honoring user-supplied custom `amdxcffx64.dll` overrides (`vulmet-cli fsr4 import-ffx` / `--amdxcffx-file`).
- **Default Auto-Download & Dual-Mode Reversible Deployment**:
  - Automatically downloads & PE64/SHA-256 verifies official GPUOpen FFX 2.4.0 DLLs and MIT-licensed OptiScaler `v0.9.5` into managed layers (zero proprietary binaries in Git).
  - Smart `auto` mode uses zero-injection native upgrade for modular FSR 3.1 games and reversible SHA-256-backed OptiScaler deployment (`apply` / `restore`) for static FSR / DLSS / XeSS titles.
- **Global Default + Per-Game GUI & CLI Controls**: Unified toggles across General Settings, per-app configuration sheet, and `vulmet-cli`:
  - Upgrade Mode (`Auto` / `Native` / `OptiScaler` / `Off`), Watermark Display (off by default), Model Override (`Auto` / `fp8` / `int8` / `int8_lite` / `int8_rdna2`), MLFG (`Auto` / `On` / `Off`), OptiScaler Input Source (`Auto` / `DLSS` / `XeSS` / `FSR`), plus advanced `OverlayMenu` and `Dxgi` spoofing switches with inline hints, live GPU tier badge, runtime readiness status, and one-click Prepare / Restore actions.

### 2. Official Upstream Mesa Vulkan HUD (`VK_LAYER_MESA_overlay`)
- Replaced the legacy floating AppKit/CGWindowList hand-rolled HUD (`PerformanceHUDManager` + `ACCELVK_WSI_STATS` log scraping) with upstream Mesa **`VK_LAYER_MESA_overlay`** bundled in **AccelVK v0.2.2**.
- Configured via standard `VK_ADD_LAYER_PATH` + `VK_INSTANCE_LAYERS=VK_LAYER_MESA_overlay` + `VK_LAYER_MESA_OVERLAY_CONFIG` with 3 clean presets (**Off** / **Compact: FPS + Frame Time** / **Detailed: Graphs & Stats**) and 4 screen corners across GUI, Menu Bar, and `vulmet-cli` (`--hud`, `--hud-corner`).
- Zero `Metal.framework` linkage, zero overhead when disabled, covers DX12 (`vkd3d-proton`), DX9–11 (`DXVK`), and native Vulkan uniformly while preserving `vulmet-cli telemetry` hardware sampling untouched.

### 3. First-Class Headless CLI Controller (`vulmet-cli`) & GUI Automation Hooks
- `/Applications/Vulmet.app/Contents/MacOS/vulmet-cli` built, inside-out signed, and bundled alongside `Vulmet.app` (APFS case-insensitive safe).
- Covers `version`, `status`, `doctor`, `library`, `prefix`, `runtime prepare`, `probe-fsr4`, `fsr4 status|prepare|import-ffx|scan|apply|restore`, `env`, `launch`, `exec` (with `--log-dir`, `--circuit-breaker`, `--hud`, `--fsr4-*`), `telemetry`, `capture` (lossless 8-bit/10-bit PNG), and `cache inspect|prune-corrupt`.
- GUI debug hooks: `VULMET_AUTOLAUNCH_TARGET`, `VULMET_SESSION_LOG_FILE`/`DIR`, `VULMET_LAUNCH_EXTRA_ARGS`, and `VULMET_AUTO_QUIT_ON_EXIT=1`.

### 4. AccelVK v0.2.2 Alignment & Packaging
- Aligned default recommended AccelVK layer metadata to **`AccelVK v0.2.2`**:
  - Archive: `AccelVK-v0.2.2-macos-x86_64.tar.gz`
  - SHA-256: `c18ffb9d4bb482cfbdedd1e3980705a7686655a6c8afe96f7d7c57bb73450239`
- Bumped version metadata and HTTP `User-Agent` headers to `0.3.0`.
