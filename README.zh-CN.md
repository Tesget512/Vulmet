# Vulmet

[English](README.md) | 简体中文

![macOS 14+](https://img.shields.io/badge/macOS-14%2B-000000?logo=apple&logoColor=white)
![Arch x86_64](https://img.shields.io/badge/Arch-x86__64-0071C5)
![Swift 5.9+](https://img.shields.io/badge/Swift-5.9%2B-F05138?logo=swift&logoColor=white)
[![License: GPL-3.0-only](https://img.shields.io/badge/License-GPL--3.0--only-blue.svg)](LICENSE)

Vulmet 是面向 Intel `x86_64` Mac 的原生 SwiftUI Windows 游戏与软件启动器、容器与图形后端管理中心。它将开源 Wine 引擎、隔离容器以及多套 Direct3D/Vulkan 转译层整合进统一的 macOS 原生界面（Bundle ID：`org.vulmet.app`）。

Vulmet 的默认主栈为 **WineCX Rebased** + **AccelVK (RADV)**（搭配内置 `vkd3d-proton` 与上游 `DXVK`）；`GPTK_For_x86` / `D3DMetal-x86` 已完全解耦为可选外部运行时，默认不强制依赖，可按需在运行时自动发现或通过 `--d3dmetal-dir` 打入整合包。

> **实验性项目提示**：Vulmet 仍处于早期开发阶段，目前存在较多不成熟之处与潜在的兼容性、稳定性问题，不承诺广泛的开箱即用支持。

## 核心亮点

- **默认主栈（`WineCX Rebased` + `AccelVK (RADV)`）**：默认以 `WineCX Rebased` + `AccelVK (RADV)` + 内置 `vkd3d-proton-v3.2-vulmet.2` + 上游 `DXVK` 为核心主栈；`GPTK_For_x86` / `D3DMetal-x86` 解耦为可选外部运行时，并保留 `WineD3D`、`DXVK-macOS` 与 `DXMT` 按需切换。
- **原生 macOS 体验**：纯 SwiftUI 界面，内置简体中文 / English 双语切换、访达「打开方式 -> Vulmet」（`.exe` / `.msi` / `.bat` / `.cmd`）、菜单栏快捷控制与可定制性能 HUD。
- **Steam 与容器管理**：支持任意容器内的多盘符 Steam 游戏扫描、独立冷启动生命周期追踪、严格前缀隔离以及 macOS 系统代理同步。
- **中文与桌面软件适配**：零冗余中文字体管线与 Visual Novel / Galgame 字体替换、静默运行库安装器，以及 Electron / Chromium 2D 软件兼容回退。

## 图形后端

| 后端 | 支持 API | 底层链路 | 适用场景 | 核心特性 |
|---|---|---|---|---|
| **AccelVK (RADV)** | Direct3D 10/11/12、Vulkan 1.4 | `DX10/11/12 -> vkd3d-proton / DXVK -> Mesa RADV -> IOAccelerator` | 受支持的 AMD RDNA 显卡上的 3D 与 DX12 游戏 | 零 `Metal.framework` 的原生 Vulkan 1.4 驱动路径；内置 `vkd3d-proton-v3.2-vulmet.2`，提供 Tiled/Reserved Resources 兼容模拟（`emulate_tiled_resources`）与 `allow_fl_without_sparse`。 |
| **D3DMetal-x86** *（可选外部运行时）* | Direct3D 10/11/12、DXGI | `DX10/11/12 -> D3DMetal-x86 -> Metal 3` | 可选 / 实验性：面向支持 Metal 3 的 Intel Mac | 已从 Vulmet 主体完全解耦（`GPTK_For_x86` / `D3DMetal-x86`），非默认主栈必需组件；支持按需运行时探测或通过 `--d3dmetal-dir` 打入整合包。 |
| **DXVK (DXVK-macOS)** | Direct3D 10/11 | `DX10/11 -> DXVK-macOS -> MoltenVK -> Metal` | DirectX 10/11 游戏与 Steam 客户端界面隔离 | 自动关闭 MoltenVK Argument Buffers，改善 `steamwebhelper.exe` 商店与库界面的渲染稳定性。 |
| **DXMT** | Direct3D 10/11 | `DX10/11 -> DXMT -> 原生 Metal` | Intel Mac 下的实验性 DX10/11 后端 | 跳过 MoltenVK，将 Direct3D 10/11 直接转译至原生 Metal。 |
| **WineD3D** | Direct3D 9/10/11、OpenGL | Wine 内置 `WineD3D` | 2D 桌面软件、视觉小说、Electron / Chromium | 轻量兜底渲染；自动识别 Electron / Chromium 应用并在需要时回退至软件渲染参数。 |

## 核心功能

| 模块 | 能力摘要 |
|---|---|
| **导入与库管理** | 支持拖拽或访达「打开方式 -> Vulmet」运行 `.exe` / `.msi` 安装包；支持绿色便携目录零拷贝软链导入；自动提取 PE 图标并扫描 DLL 依赖；提供收藏、时长统计、自定义封面、启动预设、存档备份、菜单栏快捷控制与性能 HUD。 |
| **Steam 集成与生命周期** | 通用多盘符 Steam 扫描器，解析任意容器内的 `libraryfolders.vdf` 与 `dosdevices/` 挂载盘符；与普通条目平等注册至主页；内建 CEF 黑屏缓解及与 Steam 宿主解耦的冷启动游戏进程追踪，停止游戏不会误杀 Steam。 |
| **容器、代理与显示元数据** | 严格前缀隔离、容器槽位引擎继承、外部前缀挂载、`.tar.gz` 备份/恢复、Retina 与 DPI 缩放、实时进程监视；将 macOS 原生系统代理全通道同步至环境变量、`ALL_PROXY`、WinHTTP 与 `DefaultConnectionSettings`；冷启动 `wineserver` 后自动补全并幂等同步 Display Class 显卡驱动注册表元数据。 |
| **中文字体与视觉小说适配** | 思源系列与霞鹜中文字体多字重目录，打包为零冗余 `.ttc` 别名并自动完成 Windows 字体映射与冲突字体隔离；提供 Visual Novel / Galgame 专用字体替换；内置常用运行库原生静默安装器及分类 Winetricks 浏览器。 |
| **Wine 引擎、图形层与诊断** | 内置 SHA-256 校验引擎目录（WineCX、WineCX Rebased、Gcenx Staging/Devel/Wine 12 RC，同时兼容只读 CrossOver 容器）；一键下载并自动同步 AccelVK、`vkd3d-proton`、DXVK、DXMT 与 D3DMetal-x86；统一着色器缓存管理并内置 Win64 图形/音频探针（`vulmet-probe.exe`）。 |

## 运行与构建环境

| 项目 | 要求 |
|---|---|
| **操作系统** | macOS 14.0+（最低要求）；已在 macOS 26.x 实测验证 |
| **架构** | Intel `x86_64` |
| **显卡** | 使用 `AccelVK (RADV)` 推荐 AMD RDNA2/RDNA1（已在 Radeon RX 6750 GRE 12GB 实机验证）；使用 `D3DMetal-x86`、`DXVK`、`DXMT` 需支持 Metal 3 的 AMD 或 Intel GPU；`WineD3D` 适用于任意 macOS 支持的显卡 |
| **构建依赖** | Xcode Command Line Tools（`DEVELOPER_DIR=/Library/Developer/CommandLineTools`）与 Swift 5.9+，构建时使用标准苹果 CLT 路径（`/usr/bin:/bin:/usr/sbin:/sbin`） |
| **应用与数据路径** | Bundle ID `org.vulmet.app`；应用路径 `/Applications/Vulmet.app`；默认支持目录 `~/Library/Application Support/Vulmet/`（缓存位于 `~/Library/Caches/Vulmet/`，日志位于 `~/Library/Logs/Vulmet/`） |

## 构建与打包

构建原生 macOS 二进制时请始终使用标准系统 `PATH`，避免 MinGW / Wine 工具链干扰编译。

### 常用命令

```sh
# 运行测试套件
swift test

# 构建纯 UI 版 Vulmet.app 并安装到 /Applications
#（自动清理 dist/Vulmet.app 并刷新 LaunchServices 去重）
DEVELOPER_DIR=/Library/Developer/CommandLineTools PATH="/usr/bin:/bin:/usr/sbin:/sbin" \
  ./scripts/build-app.sh --install

# 构建内置 D3DMetal-x86 的整合版 Vulmet.app 并安装
DEVELOPER_DIR=/Library/Developer/CommandLineTools PATH="/usr/bin:/bin:/usr/sbin:/sbin" \
  ./scripts/build-app.sh --d3dmetal-dir /path/to/D3DMetal-x86-macos-x86_64 --install
```

如需显式指定 `.app` 版本号与 `.zip` 产物名，可在命令前添加 `RELEASE_VERSION=v0.4.3`。

### MangoHud Vulkan 性能浮层

Vulmet 在打包时内置可选的 x86_64 MangoHud Layer；上游 dylib 不存入本仓库。默认从 `../MangoHud-macOS/dist/MangoHud-macos-layer/explicit_layer.d/` 读取。构建时可用 `MANGOHUD_LAYER_DIR` 指定其他可信组件包或 `explicit_layer.d` 目录，并用 `MANGOHUD_LICENSE` 指定对应许可文件。

设置 > 性能浮层支持在 AccelVK 游戏运行期间随时开关「在游戏中显示」并实时调整 MangoHud 预设、布局、位置、字号、透明度、圆角与监控项（原子写入受管 `MangoHud.conf` 并由游戏内热重载即时生效，无需重启游戏），同时提供接入宿主机真实硬件遥测与实时帧率曲线的 1:1 样式预览。MangoHud 样式由应用与 CLI 共用。`vulmet-cli hud status --json` 可查看当前使用内置组件还是用户覆盖版本；启动支持 `--hud-backend off|mangohud|mesa` 与 `--hud-preset minimal|horizontal|detailed|custom`，旧版 `--hud` 参数仍用于 Mesa Overlay。用户覆盖组件位于 `~/Library/Application Support/Vulmet/Layers/MangoHud/override/explicit_layer.d/`，可在高级组件区域恢复内置版本。

界面仅提供 macOS MangoHud 采集器支持的指标；当前硬件未上报的值会保持隐藏。

### CLI 控制与自动化测试调试接口

`Vulmet.app` 内置签名命令行控制器 `/Applications/Vulmet.app/Contents/MacOS/vulmet-cli`，同时为 GUI 提供自动化调试环境变量钩子：

- **工作区与库查询**：`vulmet-cli version [--json]`、`vulmet-cli status [--json]`、`vulmet-cli doctor [--json]`、`vulmet-cli library list [--json]`、`vulmet-cli library show <query> [--json]`
- **容器与运行时控制**：`vulmet-cli prefix list|ps|kill|sync-gpu <prefix>`、`vulmet-cli runtime prepare [--accelvk-dir <dir>] [--dll-overlay-dir <dir>]`、`vulmet-cli env <query-or-prefix> [flags] [--format shell|json]`
- **无头启动与性能剖析**：`vulmet-cli launch <query> [options]` 与 `vulmet-cli exec --prefix <name-or-path> --exe <path> [options] [-- args...]`，原生支持 `--log-dir`（统一落盘 `stdout.log`/`stderr.log`/`frame_prof.log`/`gpu_telemetry.csv`/`session.json`）、`--perf-stats`、`--wsi-stats`、`--info-log`、`--wsi-dump-*`、`--dll-overlay-dir`、`--virtual-gamepad <off|all|xinput13|xinput14>`、`--ensure-steam-host`、`--circuit-breaker` 与 `--timeout`
- **自动化虚拟手柄工具**：`vulmet-cli gamepad status|reset|press|hold|stick`（内置编译自 `scripts/virtual-gamepad/` 且带 `"Wine builtin DLL"` 签名的 `xinput1_3`/`xinput1_4`/`xinput9_1_0` DLL，零侵入游戏与容器目录；详见 [docs/AUTOMATION_DEBUGGING.md](docs/AUTOMATION_DEBUGGING.md)）
- **GPU 遥测、无损抓帧与缓存维护**：`vulmet-cli telemetry [--interval <s>] [--count <n>] [--csv <path>] [--circuit-breaker] [--json]`、`vulmet-cli capture --dump-dir <dir> --trigger <path> --out <png> [--10bit]`、`vulmet-cli cache inspect|prune-corrupt [--since <epoch>] [--until <epoch>] [--dry-run] [--json]`
- **GUI 自动化调试环境变量**：`VULMET_AUTOLAUNCH_TARGET=<uuid|appID|title|steam>`、`VULMET_SESSION_LOG_FILE=<path>` / `VULMET_SESSION_LOG_DIR=<dir>`、`VULMET_LAUNCH_EXTRA_ARGS="<args>"`、`VULMET_AUTO_QUIT_ON_EXIT=1`

### `scripts/build-app.sh` 主要参数

| 参数 | 说明 |
|---|---|
| `--install` | 将签名后的 `Vulmet.app` 安装至 `/Applications`（或 `--install-dir`），默认删除 `dist/Vulmet.app` 并刷新 LaunchServices 以避免重复图标。 |
| `--install-dir <dir>` | 指定 `--install` 的目标安装目录（默认 `/Applications`）。 |
| `--d3dmetal-dir <dir>` | 将解压后的 `D3DMetal-x86` 发布目录（含 `bin/`、`lib/`、`share/`）一并打包进 `Vulmet.app/Contents/Resources/`。 |
| `--runtime-dir <dir>` / `--cli-dir <dir>` | 手动指定 `D3DMetal-x86` 运行时或 `gptk-x86` CLI 目录，覆盖 `--d3dmetal-dir` 自动探测结果。 |
| `--out-dir <dir>` | 指定打包产物及 `.zip` / `.sha256` 的输出目录（默认 `./dist`）。 |
| `--candidate <label>` | 生成并行测试的候选版包（`Vulmet (<label>).app`），使用独立候选 Bundle ID。 |
| `--keep-dist-app` | 执行 `--install` 后保留 `dist/Vulmet.app`，不自动清理。 |

> **兼容性说明**：可通过环境变量 `VULMET_DATA_DIR` 自定义支持目录（同时只读向后兼容 `PORT86_DATA_DIR`）。既有 `port86.*` 偏好设置、旧容器内的 `Port86Apps` 链接及 `v3.2-port86.2` 图形层记录均保持平滑识别。

## 关联项目与许可证

| 仓库 | 角色定位 | 许可证 |
|---|---|---|
| **[Tesget512/Vulmet](https://github.com/Tesget512/Vulmet)** *（本仓库）* | macOS 原生 SwiftUI 启动器、容器与图形后端管理中心 | [GPL-3.0-only](LICENSE) |
| **[Tesget512/AccelVK](https://github.com/Tesget512/AccelVK)** | 纯用户态 Vulkan 1.4 驱动（基于 `IOAccelerator` 的 Mesa RADV + ACO，零 `Metal.framework`） | `GPL-3.0-only` |
| **[Tesget512/GPTK_For_x86](https://github.com/Tesget512/GPTK_For_x86)** | `gptk-x86` 命令行工具、运行时加载器、诊断工具与测试套件 | `GPL-3.0` |
| **[Tesget512/mullion](https://github.com/Tesget512/mullion)** *（`x86-d3dmetal` 分支）* | `D3DMetal-x86` Direct3D 10/11/12 至 Metal 3 转译引擎 | `LGPL-2.1-or-later` |

**整合包分发说明**：`Vulmet` 本体采用 `GPL-3.0-only` 许可证；通过 `--d3dmetal-dir` 构建的整合版 `Vulmet.app` 同时包含 `GPL-3.0`（`gptk-x86`、`gptk-x86-doctor`）与 `LGPL-2.1-or-later`（`D3DMetal-x86`）组件，分发二进制整合包时须遵循对应协议的源码提供义务。
