# Vulmet

[English](README.md) | 简体中文

![macOS 14+](https://img.shields.io/badge/macOS-14%2B-000000?logo=apple&logoColor=white)
![Arch x86_64](https://img.shields.io/badge/Arch-x86__64-0071C5)
![Swift 5.9+](https://img.shields.io/badge/Swift-5.9%2B-F05138?logo=swift&logoColor=white)
[![License: GPL-3.0-only](https://img.shields.io/badge/License-GPL--3.0--only-blue.svg)](LICENSE)

Vulmet 是面向 Intel `x86_64` Mac 的原生 SwiftUI Windows 游戏与软件启动器、Wine 容器管理器及图形后端调度中心（Bundle ID：`org.vulmet.app`）。

Vulmet 以 **WineCX Rebased**（默认启用 `WINEMSYNC=1`）和**双原生 Mesa Vulkan 后端**为核心：**AMD AccelVK（`v0.2.4`）** 面向受支持的 AMD RDNA 显卡，**NVIDIA NVK（`Beta`）** 对齐 `HighDelay/nvidia-macos-driver-nvk` 面向 Intel macOS 上的 NVIDIA 显卡。`Vulmet.app` 仅内置开源组件，严禁且绝不内嵌任何第三方非 GPL 或 NVIDIA 二进制文件。

> **实验性项目提示**：Vulmet 仍处于积极开发阶段，其中 NVIDIA NVK 支持当前为 **Beta** 状态。使用过程中可能存在兼容性或稳定性问题，不承诺对所有 Windows 游戏或应用开箱即用。

## 核心亮点

- **双原生 Mesa Vulkan 后端**：
  - **AMD AccelVK（`v0.2.4`，默认 `WINEMSYNC=1`）**：基于 `IOAccelerator` 的纯用户态 Vulkan 1.4（`Mesa RADV + ACO`，零 `Metal.framework`），搭配内置 `vkd3d-proton-v3.2-vulmet.2` 与上游 `DXVK`。
  - **NVIDIA NVK（`Beta`）**：对齐 `HighDelay/nvidia-macos-driver-nvk` 与 `yaagl-nvk`，支持 `/Library/GPUBundles/nvmtl/wine` 与 IORegistry（`NVAccel`/`NVRM`）双层就绪探测、可选纯用户态 `wine-nvk-provider-*.tar.gz` 拉取与 `SHA256SUMS` 校验、跨后端 DLL / `NGXCore` 自动清理、NVK 原生 HUD、版本门禁 DLSS Super Resolution，且 `Vulmet.app` 零内嵌非 GPL 二进制。
- **内置开源伴生组件栈**：随包集成 **`MangoHud-macOS v0.1.3-macos`**（实时热更新、非游戏进程默认黑名单、小 Swapchain 过滤、NVIDIA `NVAccel` 遥测与不可用传感器隐藏保护）、**`MacDrvInputShim v1.4.0`**（1x 非 HiDPI 防误翻倍与 1x/2x 动态 Retina/DPI 同步、单应用独立 HiDPI `RetinaMode`、窗口/无边框防溢出约束、相对鼠标修复）与 **`AMDShim v1.0.1`**（开源 AGS/ADL2 兼容垫片）。
- **已安装组件自动更新提醒**：启动后在后台按 12 小时节流静默检查已安装的 Wine 引擎（`WineCX Rebased`、`Gcenx Wine`）、`AccelVK`、翻译层（`vkd3d-proton`、`DXVK`、`DXMT`）以及已安装或匹配硬件的 `NVIDIA NVK` 上游新版（统一复用 GitHub CDN 加速/镜像回退与 `ETag`/`304` 零配额校验），提供非侵入式徽标/横幅提示、跳过指定版本与 SHA-256 校验一键更新。
- **容器与交互体验增强**：关联 `Retina + DPI` 预设及按主屏 HiDPI 状态门控的 `.auto` Steam 界面缩放、按本机 GPU 自适应的图形层排序、多盘符 Steam 扫描与独立冷启动生命周期追踪及 Steam IPC 转发、`winecfg` 动态 UTF-8 本地化、4 域 macOS 系统代理同步，以及 `vulmet-cli` 自动化控制。
- **中文字体与桌面软件适配**：零冗余 `.ttc` 中文字体管线与 Visual Novel / Galgame 字体替换、原生静默运行库安装器，以及 Electron / Chromium 软件渲染回退。

## 图形后端

| 后端 | 支持 API | 底层链路 | 适用场景 | 核心特性 |
|---|---|---|---|---|
| **AccelVK (RADV) `v0.2.4`** | Direct3D 9/10/11/12、Vulkan 1.4 | `DX9/10/11/12 -> DXVK / vkd3d-proton -> Mesa RADV -> IOAccelerator` | AMD RDNA 显卡默认主力图形栈 | 零 `Metal.framework` 纯用户态 Vulkan 1.4 驱动；默认启用 `WINEMSYNC=1`；内置 `vkd3d-proton-v3.2-vulmet.2`（`allow_fl_without_sparse`、`emulate_tiled_resources`）、`AMDShim v1.0.1` 与 `MangoHud-macOS v0.1.3-macos`。 |
| **NVIDIA NVK（`Beta`）** | Direct3D 10/11/12、Vulkan | `DX10/11/12 -> NVK patched DXVK / vkd3d-proton -> Mesa NVK -> NVMTL` | 已安装 `HighDelay/nvidia-macos-driver-nvk` 的 NVIDIA 显卡 | 磁盘 manifest + IORegistry（`NVAccel`/`NVRM`）双层就绪校验；CoW 运行时防 MoltenVK 回落；WOW64 安全 `n,b` 覆写；独立 NVK 着色器缓存；跨后端切换自动清理冲突 DLL 与 `NGXCore`；NVK 原生 HUD（`WINE_NVK_HUD`）；版本门禁 DLSS Super Resolution；`MacDrvInputShim` 独立开关；自动跳过 `AMDShim` 与 `MangoHud-macOS`。 |
| **DXVK (DXVK-macOS)** | Direct3D 10/11 | `DX10/11 -> DXVK-macOS -> MoltenVK -> Metal` | DX10/11 兼容回退与 Steam 客户端界面隔离 | 自动关闭 MoltenVK Argument Buffers，改善 `steamwebhelper.exe` 商店与库界面渲染稳定性。 |
| **DXMT** | Direct3D 10/11 | `DX10/11 -> DXMT -> 原生 Metal` | 支持 Metal 3 的 Intel Mac 实验性 DX10/11 后端 | 跳过 MoltenVK，将 Direct3D 10/11 直接转译至原生 Metal。 |
| **WineD3D** | Direct3D 9/10/11、OpenGL | Wine 内置 `WineD3D` | 2D 桌面软件、视觉小说、Electron / Chromium | 轻量兜底渲染；自动识别 Electron / Chromium 应用并在需要时回退至软件渲染。 |
| **D3DMetal-x86** *（已冻结遗留）* | Direct3D 10/11/12、DXGI | `DX10/11/12 -> D3DMetal-x86 -> Metal 3` | 历史只读兼容外部运行时 | 已永久冻结停更；仅在宿主机已有文件时只读识别，非 AccelVK 或 NVIDIA NVK 必需组件。 |

## 内置开源伴生组件

| 组件 | 版本 | 许可证 | 作用与隔离边界 |
|---|---|---|---|
| **MangoHud-macOS** | `v0.1.3-macos` | `MIT` | AccelVK 下的实时热更新 Vulkan 性能浮层，支持宿主机遥测 1:1 预览、非游戏进程默认黑名单、小 Swapchain 过滤、NVIDIA `NVAccel` 遥测与不可用传感器隐藏保护、零 `Metal.framework` 链接与 `RTLD_NOW` 隔离（NVIDIA NVK 下默认跳过并改用 `WINE_NVK_HUD`）。 |
| **MacDrvInputShim** | `v1.4.0` | `LGPL-2.1-or-later` | 1x 非 HiDPI 防误翻倍、1x/2x 动态 Retina 与 96 DPI 回落同步、单应用独立 HiDPI `RetinaMode`、逻辑窗口/无边框防溢出约束与锁定/相对鼠标指针修复（NVIDIA NVK 下支持独立开关便于排障）。 |
| **AMDShim** | `v1.0.1` | `LGPL-2.1-or-later` | 面向 AMD AccelVK 容器的开源 `amd_ags_x64.dll` 与 `atiadlxx.dll` / `atiadlxy.dll` 兼容垫片（严禁注入 NVIDIA NVK 容器）。 |
| **vkd3d-proton（补丁版）** | `v3.2-vulmet.2` | `LGPL-2.1-or-later` | AccelVK 内置 DX12 转 Vulkan 层，支持 `allow_fl_without_sparse` 与 `emulate_tiled_resources`。 |

## 核心功能

| 模块 | 能力摘要 |
|---|---|
| **导入与库管理** | 支持拖拽 `.exe`/`.msi`/`.bat`/`.cmd` 或访达「打开方式 -> Vulmet」运行 `.exe`；支持绿色便携目录零拷贝软链导入；自动提取 PE 图标并扫描 DLL 依赖；提供收藏、游玩时长统计、自定义封面、启动预设、存档备份、菜单栏快捷控制及应用内 GitHub Releases 更新检查。 |
| **Steam 集成与生命周期** | 通用多盘符 Steam 扫描器，解析任意容器内的 `libraryfolders.vdf` 与 `dosdevices/` 挂载盘符；与普通条目平等注册至主页；内建 CEF 黑屏缓解、Steam 已运行时自动 IPC 转发启动，以及与 Steam 宿主解耦的冷启动进程追踪，停止游戏不会误杀 Steam。 |
| **容器、显示与代理** | 严格 Wine 前缀隔离、按后端可逆 DLL 部署与跨后端自动清理；关联 `Retina + DPI` 预设与单应用独立 HiDPI 分离；`winecfg` 动态 UTF-8 本地化；外部前缀挂载、`.tar.gz` 备份/恢复与实时进程监视；4 域 macOS 系统代理同步（回环直连、默认绕过 Steam 下载 CDN、支持按应用覆盖）；冷启动 `wineserver` 后幂等同步 Display Class 显卡驱动元数据。 |
| **中文字体与视觉小说适配** | 思源系列与霞鹜中文字体多字重目录，打包为零冗余 `.ttc` 别名并自动完成 Windows 字体映射与冲突字体隔离；提供 Visual Novel / Galgame 专用字体替换；内置常用运行库原生静默安装器及分类 Winetricks 浏览器。 |
| **Wine 引擎、图形层与诊断** | 内置 SHA-256 校验引擎目录（WineCX Rebased、WineCX、Gcenx Staging/Devel/Wine 12 RC，历史 CrossOver 条目仅提供无损重绑提示）；图形层界面按本机 GPU 自适应排序（纯 NVIDIA 独显置顶 NVK，AMD / 默认置顶 AccelVK）；AccelVK 与 NVK 着色器缓存独立隔离；结构化 `[Vulmet NVK Preflight]` 预检日志与内置 Win64 图形/音频探针（`vulmet-probe.exe`）。 |

## 运行与构建环境

| 项目 | 要求 |
|---|---|
| **操作系统** | macOS 14.0+（最低要求）；已在 macOS 26.x 实测验证 |
| **架构** | Intel `x86_64` |
| **显卡** | `AccelVK (RADV) v0.2.4` 推荐 AMD RDNA2/RDNA1（已在 Radeon RX 6750 GRE 12GB 实机验证）；`NVIDIA NVK (Beta)` 需 NVIDIA 显卡并已配置系统级 `HighDelay/nvidia-macos-driver-nvk` 驱动；`DXVK-macOS` / `DXMT` 需支持 Metal 3 的显卡；`WineD3D` 适用于任意 macOS 支持的显卡 |
| **构建依赖** | Xcode Command Line Tools（`DEVELOPER_DIR=/Library/Developer/CommandLineTools`）与 Swift 5.9+，构建时使用标准苹果 CLT 路径（`/usr/bin:/bin:/usr/sbin:/sbin`） |
| **应用与数据路径** | Bundle ID `org.vulmet.app`；唯一安装路径 `/Applications/Vulmet.app`；默认支持目录 `~/Library/Application Support/Vulmet/`（可通过 `VULMET_DATA_DIR` 覆盖），缓存位于 `~/Library/Caches/Vulmet/`，日志位于 `~/Library/Logs/Vulmet/` |

## 构建与打包

构建原生 macOS 二进制时请始终使用标准系统 `PATH`，避免 MinGW / Wine 工具链干扰编译。

### 常用命令

```sh
# 运行 SwiftPM 单元测试套件
PATH="/usr/bin:/bin:/usr/sbin:/sbin" swift test

# 构建并安装唯一 /Applications/Vulmet.app
#（自动清理 dist/Vulmet.app 并刷新 LaunchServices 去重）
DEVELOPER_DIR=/Library/Developer/CommandLineTools PATH="/usr/bin:/bin:/usr/sbin:/sbin" \
  ./scripts/build-app.sh --install
```

如需显式指定 `.app` 版本号与 `.zip` 产物名，可在命令前添加 `RELEASE_VERSION=v0.5.5`。

### 性能浮层（MangoHud-macOS、NVK 原生 HUD 与 Metal HUD）

Vulmet 在打包时内置 x86_64 **`MangoHud-macOS v0.1.3-macos`** Vulkan Layer；编译后的 dylib 不存入本仓库。默认从 `../MangoHud-macOS/dist/MangoHud-macos-layer/explicit_layer.d/` 读取，构建时可通过 `MANGOHUD_LAYER_DIR` 与 `MANGOHUD_LICENSE` 指定自定义来源。

在 **AccelVK** 下，「设置 > 性能浮层」支持在游戏运行期间随时开关「在游戏中显示」并实时编辑预设、布局、位置、字号、透明度、圆角与监控项（原子写入受管 `MangoHud.conf` 并实时热重载生效，无需重启游戏），同时提供接入宿主机真实遥测的 1:1 预览；默认自动过滤非游戏辅助进程与小尺寸 Swapchain。`vulmet-cli hud status --json` 可查看当前激活组件，启动支持 `--hud-backend off|mangohud|mesa` 与 `--hud-preset minimal|horizontal|detailed|custom`。

在 **NVIDIA NVK（Beta）** 下，系统默认跳过 `MangoHud-macOS` 以避免 AMD 遥测或 Vulkan Layer 冲突，请直接使用内置的 **NVK 原生 HUD** 开关（`WINE_NVK_HUD` / `NVK_HUD`，或在 `vulmet-cli` 中使用 `--nvk-hud` / `--no-nvk-hud`）。

在 **Metal 呈现回退后端**（**`D3DMetal-x86`**、**`DXMT`**、**`DXVK-macOS`** 与 **`WineD3D`**）下，Vulmet 统一支持 macOS 原生 **Metal 性能浮层**（`MTL_HUD_ENABLED=1`），支持容器级与单应用级双语开关（以及 `vulmet-cli` 的 `--metal-hud` / `--no-metal-hud`），并在 `AccelVK` 与 `NVIDIA NVK` 下严格剥离 `MTL_HUD_ENABLED`，同时避免 `MangoHud-macOS` 或 `WINE_NVK_HUD` 串流。

### CLI 控制与自动化测试调试接口

`Vulmet.app` 内置签名命令行控制器 `/Applications/Vulmet.app/Contents/MacOS/vulmet-cli`，同时为 GUI 提供自动化调试环境变量钩子：

- **工作区与库查询**：`vulmet-cli version [--json]`、`vulmet-cli status [--json]`、`vulmet-cli doctor [--json]`、`vulmet-cli library list [--json]`、`vulmet-cli library show <query> [--json]`
- **容器与运行时控制**：`vulmet-cli prefix list|ps|kill|sync-gpu <prefix>`、`vulmet-cli runtime prepare [--accelvk-dir <dir>] [--dll-overlay-dir <dir>]`、`vulmet-cli env <query-or-prefix> [flags] [--format shell|json]`
- **无头启动与后端控制**：`vulmet-cli launch <query> [options]` 与 `vulmet-cli exec --prefix <name-or-path> --exe <path> [options] [-- args...]`，支持 `--backend <accelvk|nvidia-nvk|...>`、`--nvk-dir <dir>`、`--nvk-hud` / `--no-nvk-hud`、`--nvk-dlss` / `--no-nvk-dlss`、`--no-macdrv-input-shim`、`--metal-hud` / `--no-metal-hud`、`--log-dir`、`--frame-prof`、`--perf-stats`、`--wsi-stats`、`--info-log`、`--wsi-dump-dir`、`--wsi-dump-trigger`、`--dll-overlay-dir`、`--virtual-gamepad <off|all|xinput13|xinput14>`、`--ensure-steam-host`、`--telemetry-csv`、`--circuit-breaker` 与 `--timeout`
- **自动化虚拟手柄工具**：`vulmet-cli gamepad status|reset|press|hold|stick`（内置编译自 `scripts/virtual-gamepad/` 且带 `"Wine builtin DLL"` 签名的 `xinput1_3`/`xinput1_4`/`xinput9_1_0` DLL，零侵入游戏与容器目录；详见 [docs/AUTOMATION_DEBUGGING.md](docs/AUTOMATION_DEBUGGING.md)）
- **GPU 遥测、无损抓帧与缓存维护**：`vulmet-cli telemetry [--interval <s>] [--count <n>] [--csv <path>] [--circuit-breaker] [--json]`、`vulmet-cli capture --dump-dir <dir> --trigger <path> --out <png> [--10bit]`、`vulmet-cli cache inspect|prune-corrupt [--since <epoch>] [--until <epoch>] [--dry-run] [--json]`
- **GUI 自动化调试环境变量**：`VULMET_AUTOLAUNCH_TARGET=<uuid|appID|title|steam>`、`VULMET_SESSION_LOG_FILE=<path>` / `VULMET_SESSION_LOG_DIR=<dir>`、`VULMET_LAUNCH_EXTRA_ARGS="<args>"`、`VULMET_AUTO_QUIT_ON_EXIT=1`

### `scripts/build-app.sh` 主要参数

| 参数 / 环境变量 | 说明 |
|---|---|
| `--install` | 将签名后的 `Vulmet.app` 安装至 `/Applications`（或 `--install-dir`），默认清理 `dist/Vulmet.app` 并刷新 LaunchServices 以避免重复应用条目。 |
| `--install-dir <dir>` | 指定 `--install` 的目标安装目录（默认 `/Applications`）。 |
| `--out-dir <dir>` | 指定打包产物及 `.zip` / `.sha256` 的输出目录（默认 `./dist`）。 |
| `--candidate <label>` | 生成并行测试的候选版包（`Vulmet (<label>).app`），使用独立候选 Bundle ID。 |
| `--keep-dist-app` | 执行 `--install` 后保留 `dist/Vulmet.app`，不自动清理。 |
| `RELEASE_VERSION=<tag>` | 显式指定 `Info.plist` 版本元数据与 `.zip` / `.sha256` 发布归档命名（例如 `RELEASE_VERSION=v0.5.5`）。 |
| `MANGOHUD_LAYER_DIR` / `MANGOHUD_LICENSE` | 指定自定义 `MangoHud-macOS` `explicit_layer.d` 目录及对应 MIT 许可文件。 |

## 关联项目与许可证

| 仓库 | 角色定位 | 许可证 |
|---|---|---|
| **[Tesget512/Vulmet](https://github.com/Tesget512/Vulmet)** *（本仓库）* | macOS 原生 SwiftUI 启动器、Wine 容器与图形后端管理中心 | [GPL-3.0-only](LICENSE) |
| **[Tesget512/AccelVK](https://github.com/Tesget512/AccelVK)** | AMD RDNA 纯用户态 Vulkan 1.4 驱动（基于 `IOAccelerator` 的 `Mesa RADV + ACO`，零 `Metal.framework`） | `GPL-3.0-only` |
| **[Tesget512/MangoHud-macOS](https://github.com/Tesget512/MangoHud-macOS)** | 构建时随包集成的 macOS Vulkan 性能浮层（`v0.1.3-macos`） | `MIT` |
| **[HighDelay/nvidia-macos-driver-nvk](https://github.com/HighDelay/nvidia-macos-driver-nvk)** *（外部依赖）* | 用户自行安装的 macOS NVIDIA NVK 驱动与 Wine Provider（运行时按需探测，**绝不内嵌**进 `Vulmet.app`） | `PolyForm Noncommercial` |

**分发与许可说明**：`Vulmet` 本体采用 `GPL-3.0-only` 许可证；官方发布的 `Vulmet.app` 仅随包分发开源伴生组件（`MIT` 许可的 `MangoHud-macOS` 以及 `LGPL-2.1-or-later` 许可的 `MacDrvInputShim`、`AMDShim` 与补丁版 `vkd3d-proton`），不包含任何第三方非 GPL、闭源或 NVIDIA NVK 二进制文件。
